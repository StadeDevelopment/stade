package dev.stade.transport.tor

import java.io.File
import java.net.ServerSocket
import dev.stade.backgroundFailures
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

internal const val LOCK_GRACE_MS = 300_000L

class EmbeddedTorManager(
    private val appRoot: File,
    private val virtualPort: Int = 5901,
    private val layoutProvider: () -> TorLayout,
    private val onionKeyProtection: OnionKeyProtection? = null,
    private val pidProvider: () -> Long = { currentPid() },
    private val onionKeyPublication: OnionKeyPublication = OnionKeyPublication.forRuntime(),
    private val elapsedMillis: () -> Long = { System.nanoTime() / 1_000_000L },
    private val scheduleDeadlineCheck: (Long) -> Unit = {},
    private val portProvider: (TorPortRole) -> Int = { pickFreePort() }
) : EmbeddedTorRuntime {

    private val mutex = Mutex()
    private val status = MutableStateFlow<TorStatus>(TorStatus.Idle)
    override val statusFlow: StateFlow<TorStatus> = status.asStateFlow()
    @Volatile private var runtimeJob: Job? = null
    @Volatile private var shutdownHook: Thread? = null

    @Volatile private var process: Process? = null
    @Volatile private var ready: TorReady? = null
    @Volatile private var controlPort: Int = 0
    @Volatile private var socksPort: Int = 0
    @Volatile private var controlClient: TorControlClient? = null
    @Volatile private var cookieHexCached: String? = null

    private var owner: TorLease? = null
    private var onionWithdrawn = false
    private val shutdownCoordinator = TorShutdownCoordinator(
        mutex = mutex,
        nowMillis = elapsedMillis,
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Default),
        stopRuntimeLocked = ::stopRuntime,
        publishStopped = { status.value = TorStatus.Idle },
        publishStopFailed = { failure -> status.value = TorStatus.Failed("Tor runtime did not stop: ${failure.message ?: failure::class.java.simpleName}") }
    )

    override suspend fun ensureReady(localPort: Int, bridges: TorBridgeConfig): TorReady =
        claim(TorLease(), localPort, bridges)

    override suspend fun claim(lease: TorLease, localPort: Int, bridges: TorBridgeConfig): TorReady = mutex.withLock {
        check(!lease.retired) { "Session closed" }
        owner = lease
        shutdownCoordinator.onResumeLocked()
        if (ready == null && process != null) shutdownCoordinator.invalidateLocked()
        ready?.let { cur ->
            if (!isAlive()) {
                shutdownCoordinator.invalidateLocked()
            } else {
                if (!onionWithdrawn && (localPort <= 0 || cur.onionLocalPort == localPort)) return@withLock cur
                if (localPort <= 0 && onionWithdrawn) {
                    shutdownCoordinator.invalidateLocked()
                    error("Onion listener unavailable")
                }
                val remapped = try {
                    withContext(Dispatchers.IO) { remapOnion(cur, localPort) }
                } catch (failure: Throwable) {
                    shutdownCoordinator.invalidateLocked()
                    throw failure
                }
                if (remapped != null) {
                    onionWithdrawn = false
                    return@withLock remapped
                }
                shutdownCoordinator.invalidateLocked()
            }
        }
        try {
            withContext(Dispatchers.IO) { bootInternal(localPort, bridges) }
        } catch (t: Throwable) {
            runCatching { stopRuntime() }.onFailure(t::addSuppressed)
            status.value = TorStatus.Failed(t.message ?: t::class.java.simpleName)
            throw t
        }
        ready ?: error("Tor failed to come up")
    }

    private fun bootInternal(localPort: Int, bridges: TorBridgeConfig): TorReady {
        status.value = TorStatus.Bootstrapping(0, "preparing")
        val layout = layoutProvider()
        val socks = portProvider(TorPortRole.SOCKS)
        val ctrl = portProvider(TorPortRole.CONTROL)
        val localTarget = if (localPort > 0) localPort else portProvider(TorPortRole.ONION_TARGET)
        val bridgeLines = if (bridges.enabled) bridges.allLines() else emptyList()
        if (bridges.enabled && bridgeLines.isNotEmpty() && layout.obfs4Executable == null) {
            error("Bridge support requested but the obfs4 (lyrebird) binary was not found")
        }
        val cookieFile = File(layout.dataDir, "control_auth_cookie")
        runCatching { cookieFile.delete() }
        val torrc = File(layout.dataDir, "torrc.runtime").apply {
            val logFile = File(layout.dataDir, "tor.log").absolutePath.replace('\\', '/')
            writeText(buildString {
                appendLine("DataDirectory ${layout.dataDir.absolutePath}")
                appendLine("ClientOnly 1")
                appendLine("AvoidDiskWrites 1")
                appendLine("SocksPort 127.0.0.1:$socks")
                appendLine("ControlPort 127.0.0.1:$ctrl")
                appendLine("CookieAuthentication 1")
                appendLine("CookieAuthFile ${cookieFile.absolutePath}")
                appendLine("SafeLogging 1")
                appendLine("Log notice stdout")
                val ownerPid = pidProvider()
                if (ownerPid > 0) appendLine("__OwningControllerProcess $ownerPid")
                layout.geoipFile?.let { appendLine("GeoIPFile ${it.absolutePath}") }
                layout.geoip6File?.let { appendLine("GeoIPv6File ${it.absolutePath}") }
                if (bridgeLines.isNotEmpty()) {
                    val obfs4Path = layout.obfs4Executable!!.absolutePath.replace('\\', '/')
                    appendLine("ClientTransportPlugin obfs4 exec $obfs4Path")
                    appendLine("UseBridges 1")
                    bridgeLines.forEach { line -> appendLine("Bridge $line") }
                }
            })
        }
        controlPort = ctrl
        socksPort = socks

        val pb = ProcessBuilder(layout.executable.absolutePath, "-f", torrc.absolutePath)
            .redirectErrorStream(true)
            .directory(layout.torDir)
        val proc = pb.start()
        process = proc
        val job = SupervisorJob()
        runtimeJob = job
        val scope = CoroutineScope(job + Dispatchers.IO + backgroundFailures)
        val logFile = File(layout.dataDir, "tor.log")
        scope.launch {
            runCatching {
                proc.inputStream.bufferedReader().use { reader ->
                    logFile.bufferedWriter().use { writer ->
                        var written = 0L
                        reader.forEachLine { line ->
                            runCatching {
                                if (written > MAX_LOG_BYTES) {
                                    writer.flush()
                                    return@runCatching
                                }
                                writer.write(line)
                                writer.newLine()
                                writer.flush()
                                written += line.length + 1
                            }
                        }
                    }
                }
            }
        }
        val hook = Thread { runCatching { proc.destroy() } }
        Runtime.getRuntime().addShutdownHook(hook)
        shutdownHook = hook

        val cookieHex = waitForCookie(cookieFile)
        cookieHexCached = cookieHex
        val client = waitForControl(ctrl)
        var keepClient = false
        try {
            client.authenticate(cookieHex)
            val ok = client.waitForBootstrap({ pct, summary ->
                status.value = TorStatus.Bootstrapping(pct, summary)
            }, timeoutMillis = 180_000)
            if (!ok) error("Tor bootstrap timed out")
            client.subscribeHsDescEvents()
            val keyStore = OnionKeyFile(File(appRoot, "tor/onion.key").toPath(), onionKeyProtection, onionKeyPublication)
            val existingKey = keyStore.read()
            val onion = client.addOnion(existingKey, virtualPort, localTarget)
            if (existingKey == null) keyStore.create(checkNotNull(onion.privateKey))
            status.value = TorStatus.Bootstrapping(100, "publishing onion descriptor… (~30s)")
            val published = runCatching { client.waitForOnionPublished(onion.serviceId, timeoutMillis = 60_000) }.getOrDefault(false)
            val result = TorReady(
                socksHost = "127.0.0.1",
                socksPort = socks,
                onionHostname = "${onion.serviceId}.onion",
                onionVirtualPort = virtualPort,
                onionLocalPort = localTarget,
                onionPublished = published
            )
            ready = result
            controlClient = client
            keepClient = true
            if (published) {
                runCatching { client.unsubscribeEvents() }
                status.value = TorStatus.Ready(result.onionHostname, published = true)
            } else {
                status.value = TorStatus.Ready(result.onionHostname, published = false)
                scope.launch {
                    val ok = runCatching { client.waitForOnionPublished(onion.serviceId, timeoutMillis = 240_000) }.getOrDefault(false)
                    runCatching { client.unsubscribeEvents() }
                    mutex.withLock {
                        if (ok && job.isActive && process === proc && ready === result) {
                            ready = result.copy(onionPublished = true)
                            status.value = TorStatus.Ready(result.onionHostname, published = true)
                        }
                    }
                }
            }
            return result
        } finally {
            if (!keepClient) runCatching { client.close() }
        }
    }

    override suspend fun republishOnion(): Boolean = mutex.withLock {
        if (onionWithdrawn || owner?.retired != false) return@withLock false
        val cur = ready ?: return@withLock false
        val result = runCatching {
            withContext(Dispatchers.IO) { remapOnion(cur, cur.onionLocalPort) }
        }.getOrNull()
        result != null && result.onionPublished
    }

    private class MissingOnionKey : IllegalStateException("Tor onion key missing during remap")

    private fun remapOnion(cur: TorReady, newLocalPort: Int): TorReady? {
        val proc = process ?: return null
        if (!proc.isAlive) return null
        val ctrl = controlPort
        val cookie = cookieHexCached
        val hostname = cur.onionHostname
        if (ctrl <= 0 || cookie == null || hostname == null) return null
        TorControlClient("127.0.0.1", ctrl, connectTimeoutMillis = 2_000).use { client ->
            client.authenticate(cookie)
            client.subscribeHsDescEvents()
            val keyStore = OnionKeyFile(File(appRoot, "tor/onion.key").toPath(), onionKeyProtection, onionKeyPublication)
            val existingKey = keyStore.read() ?: throw MissingOnionKey()
            runCatching { client.delOnion(hostname.removeSuffix(".onion")) }
            val onion = client.addOnion(existingKey, virtualPort, newLocalPort)
            check(onion.serviceId == hostname.removeSuffix(".onion")) { "Tor onion identity mismatch" }
            val published = runCatching {
                client.waitForOnionPublished(onion.serviceId, timeoutMillis = 45_000)
            }.getOrDefault(false)
            runCatching { client.unsubscribeEvents() }
            val result = cur.copy(
                onionHostname = "${onion.serviceId}.onion",
                onionLocalPort = newLocalPort,
                onionPublished = published
            )
            ready = result
            status.value = TorStatus.Ready(result.onionHostname, published = result.onionPublished)
            return result
        }
    }

    override fun lockDeadline(): Long = elapsedMillis() + LOCK_GRACE_MS

    fun checkLockDeadline() = shutdownCoordinator.checkDeadline()

    override suspend fun release(lease: TorLease, deadline: Long?): Unit = mutex.withLock {
        if (owner !== lease) return@withLock
        owner = null
        if (deadline == null) return@withLock shutdownCoordinator.shutdownLocked()
        val limit = minOf(deadline, lockDeadline())
        if (limit <= elapsedMillis()) return@withLock shutdownCoordinator.shutdownLocked()
        val cur = ready
        val proc = process
        val hostname = cur?.onionHostname
        val cookie = cookieHexCached
        val ctrl = controlPort
        val withdrawn = cur != null && proc != null && proc.isAlive && hostname != null && cookie != null && ctrl > 0 && runCatching {
            withContext(Dispatchers.IO) {
                TorControlClient("127.0.0.1", ctrl, connectTimeoutMillis = 2_000).use { client ->
                    client.authenticate(cookie)
                    client.delOnion(hostname.removeSuffix(".onion"))
                }
            }
        }.isSuccess
        if (withdrawn) {
            onionWithdrawn = true
            ready = cur!!.copy(onionPublished = false)
            status.value = TorStatus.Ready(hostname, published = false)
        }
        if (!withdrawn || limit <= elapsedMillis()) {
            shutdownCoordinator.shutdownLocked()
        } else {
            shutdownCoordinator.scheduleUntil(limit)
            try {
                scheduleDeadlineCheck(limit)
            } catch (failure: RuntimeException) {
                shutdownCoordinator.shutdownLocked()
                throw failure
            }
        }
    }

    override suspend fun shutdown() = mutex.withLock { shutdownCoordinator.shutdownLocked() }

    override fun isAlive(): Boolean = process?.isAlive == true

    override suspend fun invalidate() = shutdownCoordinator.invalidate()

    override suspend fun invalidateIfDead(): Boolean = shutdownCoordinator.invalidateIfDead { isAlive() }

    private fun stopRuntime(): Job? {
        ready = null
        onionWithdrawn = false
        val job = runtimeJob
        runtimeJob = null
        job?.cancel()
        runCatching { controlClient?.close() }
        controlClient = null
        val hook = shutdownHook
        shutdownHook = null
        if (hook != null) runCatching { Runtime.getRuntime().removeShutdownHook(hook) }
        val running = process
        cookieHexCached = null
        socksPort = 0
        controlPort = 0
        if (running != null) {
            try {
                running.destroy()
                if (!running.waitFor(5, java.util.concurrent.TimeUnit.SECONDS)) {
                    running.destroyForcibly()
                    check(running.waitFor(5, java.util.concurrent.TimeUnit.SECONDS)) { "Tor process did not exit" }
                }
            } finally {
                runCatching { running.inputStream.close() }
            }
        }
        process = null
        return job
    }

    private fun waitForCookie(file: File): String {
        val deadline = System.currentTimeMillis() + 20_000
        while (System.currentTimeMillis() < deadline) {
            if (file.exists() && file.length() == 32L) {
                return file.readBytes().joinToString("") { "%02x".format(it) }
            }
            Thread.sleep(100)
        }
        error("Tor control cookie not produced within timeout")
    }

    private fun waitForControl(port: Int): TorControlClient {
        val deadline = System.currentTimeMillis() + 20_000
        var last: Throwable? = null
        while (System.currentTimeMillis() < deadline) {
            try {
                return TorControlClient("127.0.0.1", port, connectTimeoutMillis = 1_000)
            } catch (t: Throwable) {
                last = t
                Thread.sleep(150)
            }
        }
        throw IllegalStateException("Tor control port did not open: ${last?.message}")
    }

    private companion object {
        const val MAX_LOG_BYTES = 2L * 1024 * 1024
    }
}

enum class TorPortRole { SOCKS, CONTROL, ONION_TARGET }

private fun pickFreePort(): Int {
    ServerSocket(0).use { return it.localPort }
}

private fun currentPid(): Long = runCatching {
    val phClass = Class.forName("java.lang.ProcessHandle")
    val currentMethod = phClass.getMethod("current")
    val handle = currentMethod.invoke(null)
    val pidMethod = phClass.getMethod("pid")
    (pidMethod.invoke(handle) as? Long) ?: 0L
}.getOrDefault(0L)


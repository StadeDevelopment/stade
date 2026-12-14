package dev.stade.permissionregression

import android.Manifest
import android.app.Activity
import android.app.Instrumentation
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.view.accessibility.AccessibilityNodeInfo
import androidx.activity.ComponentActivity
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import dev.stade.MainActivity
import dev.stade.transport.tor.OnionKeyAndroidProbe
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

class PermissionRegressionInstrumentation : Instrumentation() {
    private var arguments: Bundle = Bundle()

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        this.arguments = arguments ?: Bundle()
        start()
    }

    override fun onStart() {
        super.onStart()
        val results = Bundle()
        val outcome = runCatching { runScenario(results) }
        results.putString("passed", outcome.getOrDefault(false).toString())
        outcome.exceptionOrNull()?.let { results.putString("failure", it.javaClass.name + ": " + it.message) }
        finish(if (outcome.getOrDefault(false)) Activity.RESULT_OK else Activity.RESULT_CANCELED, results)
    }

    private fun runScenario(results: Bundle): Boolean {
        if (arguments.getString("probe") == "onion_key") {
            results.putString("probe", "onion_key")
            results.putString("sdk", Build.VERSION.SDK_INT.toString())
            return OnionKeyAndroidProbe(targetContext.cacheDir).run(results)
        }
        val scenario = PermissionScenario.valueOf(requireNotNull(arguments.getString("scenario")).uppercase())
        val grant = when (arguments.getString("decision")) {
            "allow" -> true
            "deny" -> false
            else -> error("decision must be allow or deny")
        }
        results.putString("scenario", scenario.name.lowercase())
        results.putString("decision", if (grant) "allow" else "deny")
        results.putString("sdk", Build.VERSION.SDK_INT.toString())
        val applicable = scenario.permissions.filter { it.second <= Build.VERSION.SDK_INT }.map { it.first }
        if (applicable.isEmpty()) {
            results.putString("status", "NOT_APPLICABLE_SDK")
            return true
        }
        require(applicable.none { granted(it) }) { "precondition: permissions must start ungranted" }
        val startupGrant = arguments.getString("startup_notification") == "allow"
        val activity = launchMainActivity()
        val notificationApplicable = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        if (scenario == PermissionScenario.STARTUP_NOTIFICATION) {
            answerPermissionDialog(grant)
            waitForIdleSync()
            val state = granted(Manifest.permission.POST_NOTIFICATIONS)
            results.putString("permission_state", state.toString())
            return assertAlive(activity, results) && state == grant
        }
        if (notificationApplicable && !granted(Manifest.permission.POST_NOTIFICATIONS)) {
            answerPermissionDialog(startupGrant, optional = true)
        }
        val callback = AtomicReference<Map<String, Boolean>>()
        val delivered = CountDownLatch(1)
        val launcher = AtomicReference<ActivityResultLauncher<Array<String>>>()
        runOnMainSync {
            launcher.set(
                activity.activityResultRegistry.register(
                    "permission-regression-" + scenario.name,
                    ActivityResultContracts.RequestMultiplePermissions()
                ) { result ->
                    callback.set(result)
                    delivered.countDown()
                }
            )
            launcher.get().launch(applicable.toTypedArray())
        }
        answerPermissionDialog(grant)
        val arrived = delivered.await(20, TimeUnit.SECONDS)
        runOnMainSync { launcher.get().unregister() }
        val result = callback.get().orEmpty()
        results.putString("callback_delivered", arrived.toString())
        results.putString("callback_result", applicable.joinToString(",") { "$it=${result[it]}" })
        results.putString("permission_state", applicable.joinToString(",") { "$it=${granted(it)}" })
        return arrived && assertAlive(activity, results) &&
            applicable.all { result[it] == grant && granted(it) == grant }
    }

    private fun launchMainActivity(): ComponentActivity {
        val intent = Intent(targetContext, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return startActivitySync(intent) as ComponentActivity
    }

    private fun assertAlive(activity: ComponentActivity, results: Bundle): Boolean {
        val alive = AtomicReference(false)
        runOnMainSync { alive.set(!activity.isFinishing && !activity.isDestroyed) }
        results.putString("activity_alive", alive.get().toString())
        return alive.get()
    }

    private fun granted(permission: String): Boolean =
        targetContext.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun answerPermissionDialog(grant: Boolean, optional: Boolean = false) {
        val identifiers = if (grant) ALLOW_BUTTONS else DENY_BUTTONS
        val deadline = SystemClock.uptimeMillis() + DIALOG_TIMEOUT_MILLIS
        while (SystemClock.uptimeMillis() < deadline) {
            val root = uiAutomation.rootInActiveWindow
            val owner = root?.packageName?.toString()
            if (owner != null && owner in PERMISSION_CONTROLLERS) {
                val button = identifiers.firstNotNullOfOrNull { id ->
                    RESOURCE_PREFIXES.plus(owner).distinct().firstNotNullOfOrNull { prefix ->
                        root.findAccessibilityNodeInfosByViewId("$prefix:id/$id").firstOrNull { it.isEnabled && it.isVisibleToUser }
                    }
                }
                if (button != null) {
                    check(button.performAction(AccessibilityNodeInfo.ACTION_CLICK)) { "permission dialog click failed" }
                    waitForIdleSync()
                    SystemClock.sleep(SETTLE_MILLIS)
                    return
                }
            } else if (owner != null && owner != targetContext.packageName && owner != "com.android.systemui") {
                error("unexpected foreground window while waiting for the permission dialog")
            }
            SystemClock.sleep(POLL_MILLIS)
        }
        if (!optional) error("permission dialog did not appear")
    }

    private enum class PermissionScenario(val permissions: List<Pair<String, Int>>) {
        STARTUP_NOTIFICATION(listOf(Manifest.permission.POST_NOTIFICATIONS to Build.VERSION_CODES.TIRAMISU)),
        MICROPHONE(listOf(Manifest.permission.RECORD_AUDIO to Build.VERSION_CODES.M)),
        BLUETOOTH(
            listOf(
                Manifest.permission.BLUETOOTH_SCAN to Build.VERSION_CODES.S,
                Manifest.permission.BLUETOOTH_ADVERTISE to Build.VERSION_CODES.S,
                Manifest.permission.BLUETOOTH_CONNECT to Build.VERSION_CODES.S
            )
        )
    }

    private companion object {
        val PERMISSION_CONTROLLERS = setOf("com.android.permissioncontroller", "com.google.android.permissioncontroller")
        val RESOURCE_PREFIXES = listOf("com.android.permissioncontroller")
        val ALLOW_BUTTONS = listOf("permission_allow_foreground_only_button", "permission_allow_button")
        val DENY_BUTTONS = listOf("permission_deny_button", "permission_deny_and_dont_ask_again_button")
        const val DIALOG_TIMEOUT_MILLIS = 15_000L
        const val POLL_MILLIS = 250L
        const val SETTLE_MILLIS = 750L
    }
}

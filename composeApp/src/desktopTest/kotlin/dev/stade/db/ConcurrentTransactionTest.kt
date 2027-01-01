package dev.stade.db

import java.io.File
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class ConcurrentTransactionTest {
    private val directory: File = Files.createTempDirectory("concurrent-transaction").toFile()
    private val gate = SessionGate()
    private val driver = SessionBoundDriver(
        DriverFactory().create(File(directory, "synthetic.db").absolutePath, "5a".repeat(32)), gate
    )
    private val db = driver.database()

    @AfterTest
    fun close() {
        driver.close()
        directory.deleteRecursively()
    }

    private fun whileAnotherWrites(body: () -> Unit) {
        val writing = CountDownLatch(1)
        val writer = thread {
            db.transaction {
                db.stadeDbQueries.putKv("first", byteArrayOf(1))
                writing.countDown()
                Thread.sleep(500)
            }
        }
        assertTrue(writing.await(10, TimeUnit.SECONDS))
        body()
        writer.join(10_000)
        assertFalse(writer.isAlive)
    }

    @Test
    fun aTransactionThatReadsFirstWaitsForAnotherWriter() {
        whileAnotherWrites {
            db.transaction {
                assertNull(db.stadeDbQueries.getKv("second").executeAsOneOrNull())
                db.stadeDbQueries.putKv("second", byteArrayOf(2))
            }
        }
        assertContentEquals(byteArrayOf(1), db.stadeDbQueries.getKv("first").executeAsOne())
        assertContentEquals(byteArrayOf(2), db.stadeDbQueries.getKv("second").executeAsOne())
    }

    @Test
    fun aTransactionWithAResultReadsWhatTheOtherWriterLeft() {
        whileAnotherWrites {
            val seen = db.transactionWithResult {
                val before = db.stadeDbQueries.getKv("first").executeAsOneOrNull()
                db.transaction { db.stadeDbQueries.putKv("second", byteArrayOf(2)) }
                before
            }
            assertContentEquals(byteArrayOf(1), seen)
        }
    }

    @Test
    fun countingInTransactionsLosesNothing() {
        val threads = List(4) {
            thread {
                repeat(25) {
                    db.transaction {
                        val count = db.stadeDbQueries.getKv("count").executeAsOneOrNull()?.single() ?: 0
                        db.stadeDbQueries.putKv("count", byteArrayOf((count + 1).toByte()))
                    }
                }
            }
        }
        threads.forEach { it.join(60_000) }
        assertEquals(100, db.stadeDbQueries.getKv("count").executeAsOne().single().toInt())
    }
}

package com.example.simcompanion.account

import java.security.SecureRandom
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.atomic.AtomicLong
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

const val EMAIL = "user@example.com"
const val PASSWORD = "correct horse battery"

class FakeClock(start: Long = 1_000_000) : AccountClock {
    val now = AtomicLong(start)
    override fun elapsedMillis(): Long = now.get()
    fun advance(millis: Long) { now.addAndGet(millis) }
}

/** Records each backoff; advances [clock] by it when given, so the retry budget can be exercised without waiting. */
internal class RecordingSleeper(private val clock: FakeClock? = null) : Sleeper {
    val sleeps = ConcurrentLinkedQueue<Long>()
    override fun sleep(millis: Long) {
        sleeps.add(millis)
        clock?.advance(millis)
    }
}

class MemoryFile : SecretFile {
    @Volatile var bytes: ByteArray? = null
    override fun read(): ByteArray? = bytes?.copyOf()
    override fun write(bytes: ByteArray) { this.bytes = bytes.copyOf() }
    override fun delete() { bytes = null }
}

/** AES-256-GCM with an in-memory key: the same shape as the app's Keystore sealer, for the host. */
class TestSealer : SecretSealer {
    private var key: SecretKey? = null
    var destroyed = 0

    private fun key(): SecretKey = key ?: KeyGenerator.getInstance("AES").apply { init(256) }.generateKey().also { key = it }

    override fun seal(plaintext: ByteArray): ByteArray {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key(), GCMParameterSpec(128, iv))
        return iv + c.doFinal(plaintext)
    }

    override fun open(sealed: ByteArray): ByteArray? = try {
        val k = key ?: return null
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, k, GCMParameterSpec(128, sealed, 0, 12))
        c.doFinal(sealed, 12, sealed.size - 12)
    } catch (e: Exception) {
        null
    }

    override fun destroy() {
        key = null
        destroyed++
    }
}

class CapturingLogger : AccountLogger {
    val lines = ConcurrentLinkedQueue<String>()
    override fun log(line: AccountLogLine) { lines.add(line.render()) }
}

/** A [SessionStore] whose saves can be made to fail, as a broken key store or a full disk would. */
class FlakyStore(private val inner: SessionStore) : SessionStore {
    @Volatile var failSaves = false
    @Volatile var failClears = false
    override fun load(): StoredSession? = inner.load()
    override fun save(session: StoredSession) {
        if (failSaves) throw IllegalStateException("synthetic key store failure")
        inner.save(session)
    }
    override fun clear() {
        if (failClears) throw IllegalStateException("synthetic key store failure")
        inner.clear()
    }
}

/**
 * A client wired as [AccountClient.create] wires it, against [server] through the real HttpURLConnection transport,
 * except that POST bodies are buffered by default ([UrlConnectionTransport.PostMode]: the JDK drops 401 bodies when
 * streaming; the test JVM runs with sun.net.http.retryPost=false).
 */
internal class Harness(
    origin: String,
    val clock: FakeClock = FakeClock(),
    // Advances the harness clock: a retry loop always ends by the budget (a lost attempt bound fails a test, never hangs).
    val sleeper: RecordingSleeper = RecordingSleeper(clock),
    timeouts: UrlConnectionTransport.Timeouts = UrlConnectionTransport.Timeouts(2_000, 2_000, 5_000),
    retry: RetryPolicy = RetryPolicy(),
    val log: CapturingLogger = CapturingLogger(),
    val sealer: TestSealer = TestSealer(),
    val sessionFile: MemoryFile = MemoryFile(),
    val installationFile: MemoryFile = MemoryFile(),
    val endpoint: ServiceEndpoint = ServiceEndpoint.developmentServer(origin)!!,
    postMode: UrlConnectionTransport.PostMode = UrlConnectionTransport.PostMode.BUFFERED,
) {
    val transport = UrlConnectionTransport(endpoint, USER_AGENT, timeouts, postMode = postMode)
    val api = AccountApi(transport, retry, clock, sleeper, log)
    val store = FlakyStore(SealedSessionStore(sealer, sessionFile, log))
    val installation = FileInstallationId(installationFile)
    val session = AccountSession(api, store, installation, endpoint.origin, clock, log)
    val client = AccountClient(api, session, clock, log)

    /** A second process on the same phone: same files and key, nothing in memory. */
    fun restarted(): AccountSession =
        AccountSession(api, SealedSessionStore(sealer, sessionFile, log), FileInstallationId(installationFile), endpoint.origin, clock, log)

    companion object {
        val USER_AGENT = AccountClient.userAgent("0.0.1-test")
    }
}

fun <T> Outcome<T>.ok(): T = when (this) {
    is Outcome.Ok -> value
    is Outcome.Failed -> throw AssertionError("expected success, got $error")
}

fun Outcome<*>.err(): AccountError = when (this) {
    is Outcome.Ok -> throw AssertionError("expected a failure, got success")
    is Outcome.Failed -> error
}

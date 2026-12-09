package com.example.simcompanion.selfadbprobe

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.ssl.SSLSockets
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.os.SystemClock
import android.provider.Settings
import com.example.simcompanion.selfadb.client.AdbConnection
import com.example.simcompanion.selfadb.client.AdbNotAuthorizedException
import com.example.simcompanion.selfadb.client.AdbTransport
import com.example.simcompanion.selfadb.helper.AdbStreamChannel
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperLink
import com.example.simcompanion.selfadb.helper.HelperRefusedException
import com.example.simcompanion.selfadb.key.AdbPublicKey
import com.example.simcompanion.selfadb.key.SelfSignedCertificate
import com.example.simcompanion.selfadb.pair.AdbMdns
import com.example.simcompanion.selfadb.pair.PairingException
import com.example.simcompanion.selfadb.pair.PairingSession
import com.example.simcompanion.selfadb.pair.PeerInfo
import com.example.simcompanion.selfadb.tls.AdbTls
import com.example.simcompanion.selfadb.tls.SslSocketPairingChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.Inet4Address
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.NetworkInterface
import java.net.Socket
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.cert.X509Certificate
import java.security.interfaces.RSAPrivateCrtKey
import java.security.interfaces.RSAPublicKey
import java.security.spec.PKCS8EncodedKeySpec
import java.security.spec.RSAPublicKeySpec
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import javax.net.ssl.SSLSocket

/**
 * The probe's steps (one per `am instrument` run, chosen by the `cmd` argument):
 *  info      — SDK, target, permissions, Wireless-debugging setting, installed-APK path shape, stored key.
 *  discover  — NsdManager discovery of adbd's pairing and connect services (`seconds`, default 8).
 *  pair      — find this phone's pairing service (Settings shows "Pair device with pairing code"), TLS 1.3 with
 *              Conscrypt, the exporter with adb's NUL label, SPAKE2, PeerInfo (`code`, `host`).
 *  connect   — find the connect service, CNXN/STLS/TLS/CNXN, `exec:id` (`host`).
 *  helper    — connect, start the product helper from this APK with HelperLaunch's command, check HELLO, 5 PINGs,
 *              end with BYE or by closing the stream (`end` = bye|eof), then check the helper process is gone.
 *  grant     — connect and `pm grant` WRITE_SECURE_SETTINGS to this app through its own adb connection.
 *  watch     — log Wi-Fi network callbacks and adb_wifi_enabled changes for `seconds`; with `reenable=true`, turn
 *              Wireless debugging back on once Wi-Fi is back (the S4 lifecycle rule, here as a plain timer).
 *  reenable  — put adb_wifi_enabled=1 (needs WRITE_SECURE_SETTINGS), then connect and `exec:id`.
 *  wipe      — delete the probe's stored key and pairing record.
 * Output never carries the serial, adbd's GUID or service names, addresses, ports or certificate fingerprints.
 */
class Probe(private val ctx: Context, private val args: Bundle, private val out: (String) -> Unit) {
    private val cr get() = ctx.contentResolver
    // Never shut down: NsdManager still posts unregister callbacks to it after discovery stops (a shut-down executor
    // rejects them and the rejection kills the process on NsdManager's thread).
    private val nsdExecutor = Executors.newSingleThreadExecutor { r -> Thread(r, "probe-nsd").apply { isDaemon = true } }
    private val ownAddresses: Set<InetAddress> by lazy {
        NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }.toSet()
    }

    fun run(): String {
        out("cmd=${args.getString("cmd") ?: "info"} sdk=${Build.VERSION.SDK_INT}")
        return when (val cmd = args.getString("cmd") ?: "info") {
            "info" -> info()
            "discover" -> discover()
            "pair" -> pair()
            "connect" -> connectStep()
            "helper" -> helperStep()
            "grant" -> grantStep()
            "watch" -> watchStep()
            "reenable" -> reenableStep()
            "wipe" -> wipeStep()
            else -> {
                out("unknown cmd $cmd")
                "USAGE"
            }
        }
    }

    // ---- info ----

    private fun info(): String {
        out("target=${ctx.applicationInfo.targetSdkVersion}")
        for (p in PERMISSIONS) out("perm ${p.substringAfterLast('.')}=${granted(p)}")
        out("adb_wifi_enabled=${adbWifi()} adb_enabled=${Settings.Global.getInt(cr, Settings.Global.ADB_ENABLED, -1)}")
        out("wifi=${wifiState()}")
        val apk = ctx.applicationInfo.sourceDir
        val check = runCatching { HelperLaunch.checkApkPath(apk); "OK" }.getOrElse { "FAIL ${it.message}" }
        out("apk path ${apkShape(apk)} HelperLaunch.checkApkPath=$check")
        out("key stored=${keyFile().exists()} pairing record=${pairFile().exists()}")
        return "OK"
    }

    // ---- discover ----

    private fun discover(): String {
        val seconds = args.getString("seconds")?.toIntOrNull() ?: 8
        var any = false
        for (type in listOf(AdbMdns.PAIRING_SERVICE, AdbMdns.CONNECT_SERVICE)) {
            val r = nsdFind(type, seconds * 1000L) { false }
            any = any || r.found.any { isSelf(it) }
            out("nsd ${short(type)} found=${r.found.size} self=${r.found.count { isSelf(it) }} families=${families(r.found)} error=${r.error}")
        }
        return if (any) "FOUND" else "NOT_FOUND"
    }

    // ---- pair ----

    private fun pair(): String {
        val code = args.getString("code")
        if (code == null || !code.matches(Regex("[0-9]{6}"))) {
            out("pair needs -e code NNNNNN")
            return "USAGE"
        }
        val identity = identity()
        val t0 = SystemClock.elapsedRealtime()
        val r = nsdFind(AdbMdns.PAIRING_SERVICE, 15_000) { list -> list.any { isSelf(it) } }
        val svc = r.found.firstOrNull { isSelf(it) }
        if (svc == null) {
            out("pairing service not found in 15 s (others=${r.found.size}, error=${r.error})")
            return "NO_PAIRING_SERVICE"
        }
        out("pairing service found in ${SystemClock.elapsedRealtime() - t0} ms")
        val address = pickAddress(svc)
        val ssl = try {
            tlsSocket(address, svc.port, identity)
        } catch (e: IOException) {
            out("pairing TLS failed: ${e.javaClass.simpleName}: ${safe(e.message)}")
            return "PAIR_TLS_FAILED"
        }
        ssl.use {
            out("pairing TLS ${ssl.session.protocol} ${ssl.session.cipherSuite} conscrypt=${SSLSockets.isSupportedSocket(ssl)}")
            // Whether the trailing NUL reaches the exporter (a NUL dropped or re-encoded would change the output, or not).
            val withNul = SSLSockets.exportKeyingMaterial(ssl, "adb-label\u0000", null, 64)
            val withoutNul = SSLSockets.exportKeyingMaterial(ssl, "adb-label", null, 64)
            out("exporter: 64 bytes=${withNul?.size == 64} NUL changes output=${withNul != null && withoutNul != null && !withNul.contentEquals(withoutNul)}")
            val serverCert = ssl.session.peerCertificates.first() as X509Certificate
            val channel = SslSocketPairingChannel(ssl) { s, label, length ->
                SSLSockets.exportKeyingMaterial(s, label, null, length) ?: throw IOException("exporter returned null")
            }
            val line = AdbPublicKey.line(identity.keyPair.public as RSAPublicKey, LABEL)
            return try {
                val peer = PairingSession(PairingSession.Role.CLIENT, channel).pair(code.toByteArray(Charsets.US_ASCII), PeerInfo.rsaPublicKey(line))
                pairFile().writeBytes(AdbTls.spkiSha256(serverCert))
                out("PAIRED in ${SystemClock.elapsedRealtime() - t0} ms; adbd sent peer type ${peer.type} (${if (peer.type == PeerInfo.TYPE_DEVICE_GUID) "GUID" else "other"}, ${peer.text.length} chars)")
                "PAIRED"
            } catch (e: PairingException) {
                out("pairing failed: ${e.failure}: ${safe(e.message)}")
                "PAIR_FAILED_${e.failure}"
            }
        }
    }

    // ---- connect ----

    private fun connectStep(): String {
        val identity = storedIdentity() ?: return "NO_KEY"
        val conn = openConnection(identity) ?: return "CONNECT_FAILED"
        conn.use {
            val features = conn.deviceBanner.substringAfter("features=", "").split(',').filter { it.isNotBlank() }
            out("device banner device=${conn.deviceBanner.startsWith("device::")} features=${features.size} (${features.sorted().joinToString(",")})")
            val id = conn.exec("id").readAll(10_000).toString(Charsets.UTF_8).trim()
            out("exec:id -> ${id.substringBefore(' ')} ${id.substringAfter("context=", "context=?").let { "context=$it" }}")
            return if (id.startsWith("uid=2000(shell)")) "SHELL" else "NOT_SHELL"
        }
    }

    // ---- helper ----

    private fun helperStep(): String {
        val identity = storedIdentity() ?: return "NO_KEY"
        val end = args.getString("end") ?: "bye"
        val conn = openConnection(identity) ?: return "CONNECT_FAILED"
        conn.use {
            val apk = ctx.applicationInfo.sourceDir
            val command = HelperLaunch.command(apk)
            out("helper command: ${command.replace(apk, apkShape(apk))}")
            val t0 = SystemClock.elapsedRealtime()
            val stream = conn.exec(command)
            val link = try {
                HelperLink.open(AdbStreamChannel(stream))
            } catch (e: HelperRefusedException) {
                out("helper refused: ${e.code}")
                return "HELPER_REFUSED_${e.code}"
            } catch (e: IOException) {
                out("helper did not say HELLO: ${e.javaClass.simpleName}: ${safe(e.message)}")
                return "HELPER_NO_HELLO"
            }
            val h = link.hello
            out("HELLO in ${SystemClock.elapsedRealtime() - t0} ms: protocol=${h.version} sdk=${h.sdk} uid=${h.uid} capture=${h.captureMethods.sorted()} inject=${h.injectMethods.sorted()}")
            val pongs = LinkedBlockingQueue<Int>()
            val closed = CountDownLatch(1)
            val closeInfo = AtomicReference<String>("")
            link.listen(object : HelperLink.Listener {
                override fun onPong(nonce: Int) {
                    pongs.put(nonce)
                }

                override fun onClosed(fault: FaultCode?, error: IOException?) {
                    closeInfo.set("fault=$fault error=${error?.javaClass?.simpleName}")
                    closed.countDown()
                }
            })
            val rtts = (1..5).map { n ->
                val t = System.nanoTime()
                link.ping(n)
                val got = pongs.poll(3, TimeUnit.SECONDS)
                if (got != n) {
                    out("PING $n: got $got")
                    return "HELPER_PING_FAILED"
                }
                (System.nanoTime() - t) / 1_000_000.0
            }.sorted()
            out("PING x5 round trip ms min=${"%.1f".format(rtts.first())} median=${"%.1f".format(rtts[2])} max=${"%.1f".format(rtts.last())}")
            val running = helperProcesses(conn)
            out("while running: ${running.size} helper process(es), users=${running.map { it.first }.distinct()}")
            when (end) {
                "eof" -> stream.close() // CLSE without BYE: the helper must exit on end of input
                else -> link.close()
            }
            val ended = closed.await(5, TimeUnit.SECONDS)
            out("link closed by $end: ${if (ended) closeInfo.get() else "no close callback in 5 s"}")
            Thread.sleep(1_000)
            val left = helperProcesses(conn)
            out("1 s after $end: ${left.size} helper process(es)")
            return if (h.uid == 2000 && running.isNotEmpty() && running.all { it.first == "shell" } && left.isEmpty()) "HELPER_OK" else "HELPER_CHECK_FAILED"
        }
    }

    /** (user, name) of every process named like the helper, read through our own connection with toybox ps. */
    private fun helperProcesses(conn: AdbConnection): List<Pair<String, String>> =
        conn.exec("ps -A -o USER,NAME").readAll(10_000).toString(Charsets.UTF_8).lines()
            .map { it.trim().split(Regex("\\s+")) }
            .filter { it.size >= 2 && it[1] == HelperLaunch.NICE_NAME }
            .map { it[0] to it[1] }

    // ---- grant ----

    private fun grantStep(): String {
        val identity = storedIdentity() ?: return "NO_KEY"
        val before = granted(Manifest.permission.WRITE_SECURE_SETTINGS)
        val conn = openConnection(identity) ?: return "CONNECT_FAILED"
        conn.use {
            val r = conn.exec("pm grant ${ctx.packageName} ${Manifest.permission.WRITE_SECURE_SETTINGS}").readAll(15_000)
                .toString(Charsets.UTF_8).trim()
            val after = granted(Manifest.permission.WRITE_SECURE_SETTINGS)
            out("WRITE_SECURE_SETTINGS before=$before after=$after pm output='${safe(r)}'")
            return if (after) "GRANTED" else "NOT_GRANTED"
        }
    }

    // ---- watch ----

    private fun watchStep(): String {
        val seconds = args.getString("seconds")?.toIntOrNull() ?: 60
        val reenable = args.getString("reenable") == "true"
        val thread = HandlerThread("probe-watch").apply { start() }
        val handler = Handler(thread.looper)
        val t0 = SystemClock.elapsedRealtime()
        fun ev(s: String) = out("t+${SystemClock.elapsedRealtime() - t0}ms $s")
        ev("start adb_wifi_enabled=${adbWifi()} wifi=${wifiState()} reenable=$reenable")
        var wifiUp = wifiState() == "connected"
        var reenabled = 0
        val reenableRunnable = Runnable {
            if (adbWifi() == 0 && wifiState() == "connected") {
                val ok = runCatching { Settings.Global.putInt(cr, ADB_WIFI, 1) }
                ev("re-enable: put adb_wifi_enabled=1 -> ${ok.exceptionOrNull()?.javaClass?.simpleName ?: "ok"}, now ${adbWifi()}")
                if (ok.isSuccess) reenabled++
            }
        }
        val observer = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) {
                val v = adbWifi()
                ev("setting adb_wifi_enabled=$v")
                if (reenable && v == 0 && wifiUp) {
                    handler.removeCallbacks(reenableRunnable)
                    handler.postDelayed(reenableRunnable, GRACE_MILLIS)
                }
            }
        }
        cr.registerContentObserver(Settings.Global.getUriFor(ADB_WIFI), false, observer)
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                wifiUp = true
                ev("wifi network available")
            }

            override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) {
                if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) && reenable && adbWifi() == 0) {
                    handler.removeCallbacks(reenableRunnable)
                    handler.postDelayed(reenableRunnable, GRACE_MILLIS)
                }
            }

            override fun onLost(network: Network) {
                wifiUp = false
                handler.removeCallbacks(reenableRunnable)
                ev("wifi network lost")
            }
        }
        cm.registerNetworkCallback(NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), callback, handler)
        Thread.sleep(seconds * 1000L)
        cm.unregisterNetworkCallback(callback)
        cr.unregisterContentObserver(observer)
        thread.quitSafely()
        ev("end adb_wifi_enabled=${adbWifi()} wifi=${wifiState()} re-enabled=$reenabled")
        return if (reenable) (if (adbWifi() == 1) "WATCHED_ON" else "WATCHED_OFF") else "WATCHED"
    }

    // ---- reenable ----

    private fun reenableStep(): String {
        val identity = storedIdentity() ?: return "NO_KEY"
        if (!granted(Manifest.permission.WRITE_SECURE_SETTINGS)) {
            out("WRITE_SECURE_SETTINGS not granted")
            return "NO_WSS"
        }
        val before = adbWifi()
        val t0 = SystemClock.elapsedRealtime()
        try {
            Settings.Global.putInt(cr, ADB_WIFI, 1)
        } catch (e: SecurityException) {
            out("put adb_wifi_enabled=1 refused: ${safe(e.message)}")
            return "PUT_REFUSED"
        }
        out("put adb_wifi_enabled=1 (was $before), now ${adbWifi()}")
        val conn = openConnection(identity, nsdMillis = 20_000) ?: return "CONNECT_FAILED"
        conn.use {
            val id = conn.exec("id").readAll(10_000).toString(Charsets.UTF_8).trim()
            out("connected ${SystemClock.elapsedRealtime() - t0} ms after the put; exec:id -> ${id.substringBefore(' ')}")
            return if (id.startsWith("uid=2000(shell)")) "REENABLED_SHELL" else "NOT_SHELL"
        }
    }

    private fun wipeStep(): String {
        out("deleted key=${keyFile().delete()} pairing record=${pairFile().delete()}")
        return "WIPED"
    }

    // ---- connection ----

    private fun openConnection(identity: KeyMaterial, nsdMillis: Long = 10_000): AdbConnection? {
        val t0 = SystemClock.elapsedRealtime()
        val r = nsdFind(AdbMdns.CONNECT_SERVICE, nsdMillis) { list -> list.any { isSelf(it) } }
        val svc = r.found.firstOrNull { isSelf(it) }
        if (svc == null) {
            out("connect service not found in ${nsdMillis / 1000} s (others=${r.found.size}, error=${r.error})")
            return null
        }
        out("connect service found in ${SystemClock.elapsedRealtime() - t0} ms")
        val address = pickAddress(svc)
        val raw = Socket()
        try {
            raw.connect(InetSocketAddress(address, svc.port), 5_000)
        } catch (e: IOException) {
            out("connect port: TCP failed to ${addressKind(address)}: ${e.javaClass.simpleName}: ${safe(e.message)}")
            return null
        }
        raw.tcpNoDelay = true
        val tls = AdbTls.clientContext(identity.keyPair.private, identity.certificate, AdbTls.ServerTrust.Any)
        val serverCert = AtomicReference<X509Certificate?>(null)
        val conn = try {
            AdbConnection.connect(SocketTransport(raw)) { _ ->
                val ssl = tls.socketFactory.createSocket(raw, address.hostAddress, svc.port, true) as SSLSocket
                ssl.useClientMode = true
                ssl.enabledProtocols = arrayOf(AdbTls.PROTOCOL)
                ssl.startHandshake()
                serverCert.set(ssl.session.peerCertificates.first() as X509Certificate)
                SslTransport(ssl)
            }
        } catch (e: AdbNotAuthorizedException) {
            out("connect refused: not authorized: ${safe(e.message)}")
            runCatching { raw.close() }
            return null
        } catch (e: IOException) {
            out("connect failed: ${e.javaClass.simpleName}: ${safe(e.message)}")
            runCatching { raw.close() }
            return null
        }
        val pinned = pairFile().takeIf { it.exists() }?.readBytes()
        val same = serverCert.get()?.let { c -> pinned?.let { MessageDigest.isEqual(it, AdbTls.spkiSha256(c)) } }
        out("connected over ${addressKind(address)} in ${SystemClock.elapsedRealtime() - t0} ms; adbd certificate key same as at pairing=${same ?: "unknown"}")
        return conn
    }

    private class SocketTransport(private val socket: Socket) : AdbTransport {
        override val input: InputStream = socket.getInputStream()
        override val output: OutputStream = socket.getOutputStream()
        override fun close() = socket.close()
    }

    private class SslTransport(private val socket: SSLSocket) : AdbTransport {
        override val input: InputStream = socket.inputStream
        override val output: OutputStream = socket.outputStream
        override fun close() = socket.close()
    }

    private fun tlsSocket(address: InetAddress, port: Int, identity: KeyMaterial): SSLSocket {
        val tls = AdbTls.clientContext(identity.keyPair.private, identity.certificate, AdbTls.ServerTrust.Any)
        val raw = Socket()
        raw.connect(InetSocketAddress(address, port), 5_000)
        val ssl = tls.socketFactory.createSocket(raw, address.hostAddress, port, true) as SSLSocket
        ssl.useClientMode = true
        ssl.enabledProtocols = arrayOf(AdbTls.PROTOCOL)
        ssl.soTimeout = 15_000
        ssl.startHandshake()
        return ssl
    }

    // ---- NSD ----

    private data class Found(val name: String, val port: Int, val hosts: List<InetAddress>)
    private class NsdResult(val found: List<Found>, val error: String?)

    private fun nsdFind(type: String, millis: Long, stopWhen: (List<Found>) -> Boolean): NsdResult {
        val nsd = ctx.getSystemService(NsdManager::class.java)
        val found = CopyOnWriteArrayList<Found>()
        val error = AtomicReference<String?>(null)
        val executor = nsdExecutor
        val callbacks = CopyOnWriteArrayList<NsdManager.ServiceInfoCallback>()
        val started = CountDownLatch(1)
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) = started.countDown()
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                error.set("discovery start failed code=$errorCode")
                started.countDown()
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                val cb = object : NsdManager.ServiceInfoCallback {
                    override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) {
                        error.set("resolve registration failed code=$errorCode")
                    }

                    override fun onServiceUpdated(info: NsdServiceInfo) {
                        if (info.port > 0 && info.hostAddresses.isNotEmpty()) {
                            found.removeAll { it.name == info.serviceName }
                            found += Found(info.serviceName, info.port, info.hostAddresses.toList())
                        }
                    }

                    override fun onServiceLost() {}
                    override fun onServiceInfoCallbackUnregistered() {}
                }
                callbacks += cb
                runCatching { nsd.registerServiceInfoCallback(serviceInfo, executor, cb) }
                    .onFailure { error.set("resolve ${it.javaClass.simpleName}: ${safe(it.message)}") }
            }
        }
        try {
            nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: RuntimeException) {
            return NsdResult(emptyList(), "discoverServices ${e.javaClass.simpleName}: ${safe(e.message)}")
        }
        started.await(5, TimeUnit.SECONDS)
        val deadline = SystemClock.elapsedRealtime() + millis
        while (SystemClock.elapsedRealtime() < deadline && !stopWhen(found)) Thread.sleep(100)
        callbacks.forEach { runCatching { nsd.unregisterServiceInfoCallback(it) } }
        runCatching { nsd.stopServiceDiscovery(listener) }
        return NsdResult(found.toList(), error.get())
    }

    private fun isSelf(f: Found) = f.hosts.any { it in ownAddresses }

    private fun pickAddress(f: Found): InetAddress = when (args.getString("host") ?: "loopback") {
        "resolved" -> f.hosts.filter { it in ownAddresses }.let { own -> own.firstOrNull { it is Inet4Address } ?: own.first() }
        else -> InetAddress.getByName("127.0.0.1")
    }

    private fun addressKind(a: InetAddress) = when {
        a.isLoopbackAddress -> "loopback"
        a is Inet4Address -> "own-ipv4"
        a.isLinkLocalAddress -> "own-ipv6-linklocal"
        else -> "own-ipv6"
    }

    private fun families(list: List<Found>) = list.flatMap { f -> f.hosts.map { if (it is Inet4Address) "v4" else "v6" } }.distinct().sorted()

    private fun short(type: String) = if (type == AdbMdns.PAIRING_SERVICE) "pairing" else "connect"

    // ---- key ----

    private class KeyMaterial(val keyPair: KeyPair, val certificate: X509Certificate)

    private fun keyFile() = File(ctx.noBackupFilesDir, "probe-adbkey.pk8")
    private fun pairFile() = File(ctx.noBackupFilesDir, "probe-pair-spki.bin")

    /** The stored key, or a new RSA-2048 one (the probe's only; the product keeps its key Keystore-wrapped, S5). */
    private fun identity(): KeyMaterial = storedIdentity(quiet = true) ?: run {
        val g = KeyPairGenerator.getInstance("RSA")
        g.initialize(2048, SecureRandom())
        val kp = g.generateKeyPair()
        keyFile().writeBytes(kp.private.encoded)
        out("key created (RSA-2048)")
        KeyMaterial(kp, SelfSignedCertificate.create(kp))
    }

    private fun storedIdentity(quiet: Boolean = false): KeyMaterial? {
        val f = keyFile()
        if (!f.exists()) {
            if (!quiet) out("no stored key: run pair first")
            return null
        }
        val kf = KeyFactory.getInstance("RSA")
        val priv = kf.generatePrivate(PKCS8EncodedKeySpec(f.readBytes())) as RSAPrivateCrtKey
        val pub = kf.generatePublic(RSAPublicKeySpec(priv.modulus, priv.publicExponent))
        val kp = KeyPair(pub, priv)
        if (!quiet) out("key loaded")
        return KeyMaterial(kp, SelfSignedCertificate.create(kp))
    }

    // ---- small helpers ----

    private fun granted(p: String) = ctx.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED
    private fun adbWifi() = Settings.Global.getInt(cr, ADB_WIFI, -1)

    private fun wifiState(): String {
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "no active network"
        return if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) "connected" else "not wifi"
    }

    /** The install path with its random directory names masked: only the shape is recorded. */
    private fun apkShape(path: String) =
        path.replace(Regex("~~[^/]+"), "~~R").replace(Regex("(${Regex.escape(ctx.packageName)})-[^/]+"), "$1-R")

    companion object {
        const val ADB_WIFI = "adb_wifi_enabled"
        const val LABEL = "simcompanion-probe@gateway"
        const val GRACE_MILLIS = 5_000L
        val PERMISSIONS = listOf(
            Manifest.permission.INTERNET,
            "android.permission.ACCESS_LOCAL_NETWORK",
            Manifest.permission.WRITE_SECURE_SETTINGS,
        )

        /** Messages may carry addresses or adbd's service name: mask them before they reach a log. */
        fun safe(s: String?): String = (s ?: "")
            .replace(Regex("""\b\d{1,3}(\.\d{1,3}){3}\b"""), "IP")
            .replace(Regex("""\b[0-9a-fA-F]{1,4}(:[0-9a-fA-F]{0,4}){2,7}(%\w+)?"""), "IP6")
            .replace(Regex("""adb-[A-Za-z0-9._-]+"""), "adb-NAME")
            .replace(Regex("""\bport \d+"""), "port N")
            .take(300)
    }
}

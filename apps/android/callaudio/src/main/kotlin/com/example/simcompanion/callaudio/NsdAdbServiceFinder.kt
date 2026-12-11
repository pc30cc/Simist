package com.example.simcompanion.callaudio

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.SystemClock
import androidx.annotation.RequiresApi
import java.net.InetAddress
import java.net.NetworkInterface
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

/** Finds the port of this phone's own adbd service of an mDNS [type]; null when not seen within the time. */
fun interface AdbServiceFinder {
    fun findOwnPort(type: String, timeoutMillis: Long): Int?
}

/**
 * [AdbServiceFinder] over Android's NsdManager (the code path proven on the phone in EV-SELFADB-PROBE-1, lifted from
 * the debug probe). Android 14+ resolves with `registerServiceInfoCallback`; Android 13 (our minSdk) with the older
 * `resolveService`, one resolution at a time (that API refuses concurrent ones). Blocking: call it off the main thread.
 * Android 17 needs `ACCESS_LOCAL_NETWORK` for NsdManager to see the service (declared in this module's manifest).
 * Nothing found is logged: service names, addresses and ports stay out of logs.
 */
class NsdAdbServiceFinder(
    context: Context,
    private val ownAddresses: () -> Set<InetAddress> = ::interfaceAddresses,
) : AdbServiceFinder {
    private val nsd = context.getSystemService(NsdManager::class.java)

    override fun findOwnPort(type: String, timeoutMillis: Long): Int? {
        val found = CopyOnWriteArrayList<OwnAdbService.Resolved>()
        val own = ownAddresses()
        val stopResolving = resolver(found)
        val started = CountDownLatch(1)
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) = started.countDown()
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) = started.countDown()
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) = Unit
            override fun onDiscoveryStopped(serviceType: String) = Unit
            override fun onServiceLost(serviceInfo: NsdServiceInfo) = Unit
            override fun onServiceFound(serviceInfo: NsdServiceInfo) = stopResolving.resolve(serviceInfo)
        }
        try {
            nsd.discoverServices(type, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: RuntimeException) {
            return null
        }
        try {
            started.await(START_WAIT_MILLIS, TimeUnit.MILLISECONDS)
            val deadline = SystemClock.elapsedRealtime() + timeoutMillis
            while (SystemClock.elapsedRealtime() < deadline) {
                OwnAdbService.pick(found, own)?.let { return it }
                Thread.sleep(POLL_MILLIS)
            }
            return OwnAdbService.pick(found, own)
        } finally {
            stopResolving.close()
            runCatching { nsd.stopServiceDiscovery(listener) }
        }
    }

    private interface Resolver : AutoCloseable {
        fun resolve(info: NsdServiceInfo)
        override fun close()
    }

    private fun resolver(into: MutableList<OwnAdbService.Resolved>): Resolver =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) CallbackResolver(into) else LegacyResolver(into)

    /** Android 14+: one ServiceInfoCallback per found service, all unregistered at the end. */
    @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
    private inner class CallbackResolver(private val into: MutableList<OwnAdbService.Resolved>) : Resolver {
        private val callbacks = CopyOnWriteArrayList<NsdManager.ServiceInfoCallback>()

        override fun resolve(info: NsdServiceInfo) {
            val cb = object : NsdManager.ServiceInfoCallback {
                override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) = Unit
                override fun onServiceUpdated(updated: NsdServiceInfo) {
                    if (updated.port > 0) {
                        into += OwnAdbService.Resolved(updated.serviceName, updated.port, updated.hostAddresses.toList())
                    }
                }

                override fun onServiceLost() = Unit
                override fun onServiceInfoCallbackUnregistered() = Unit
            }
            callbacks += cb
            runCatching { nsd.registerServiceInfoCallback(info, NSD_EXECUTOR, cb) }
        }

        override fun close() {
            callbacks.forEach { runCatching { nsd.unregisterServiceInfoCallback(it) } }
        }
    }

    /** Android 13: `resolveService`, strictly one at a time; the rest wait in a queue. */
    private inner class LegacyResolver(private val into: MutableList<OwnAdbService.Resolved>) : Resolver {
        private val queue = LinkedBlockingQueue<NsdServiceInfo>()
        private var busy = false
        private var closed = false

        @Synchronized
        override fun resolve(info: NsdServiceInfo) {
            if (closed) return
            queue.put(info)
            next()
        }

        @Synchronized
        private fun next() {
            if (busy || closed) return
            val info = queue.poll() ?: return
            busy = true
            @Suppress("DEPRECATION")
            val listener = object : NsdManager.ResolveListener {
                override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) = done()
                override fun onServiceResolved(serviceInfo: NsdServiceInfo) {
                    val host = serviceInfo.host
                    if (serviceInfo.port > 0 && host != null) {
                        into += OwnAdbService.Resolved(serviceInfo.serviceName, serviceInfo.port, listOf(host))
                    }
                    done()
                }
            }
            @Suppress("DEPRECATION")
            runCatching { nsd.resolveService(info, listener) }.onFailure { busy = false }
        }

        @Synchronized
        private fun done() {
            busy = false
            next()
        }

        @Synchronized
        override fun close() {
            closed = true
            queue.clear()
        }
    }

    companion object {
        private const val START_WAIT_MILLIS = 5_000L
        private const val POLL_MILLIS = 100L

        // Never shut down: NsdManager still posts unregister callbacks to it after discovery stops (a shut-down executor
        // rejects them, and the rejection kills the process on NsdManager's thread — seen with the probe).
        private val NSD_EXECUTOR: Executor =
            Executors.newSingleThreadExecutor { r -> Thread(r, "callaudio-nsd").apply { isDaemon = true } }

        /** Every address of every interface of this phone (Wi-Fi v4/v6 and loopback). */
        fun interfaceAddresses(): Set<InetAddress> =
            runCatching { NetworkInterface.getNetworkInterfaces().toList().flatMap { it.inetAddresses.toList() }.toSet() }
                .getOrDefault(emptySet())
    }
}

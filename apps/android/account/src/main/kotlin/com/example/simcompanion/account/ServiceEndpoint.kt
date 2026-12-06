package com.example.simcompanion.account

import java.net.URI
import java.net.URISyntaxException
import java.util.Locale

/**
 * The account API's origin (ADR-0013 "Transport"). Built only through [release] (HTTPS only) or [developmentOverride]
 * (HTTPS, or plain HTTP to a loopback or emulator-host address for a local development server). Only an origin is kept:
 * scheme, host and port; no user info, path, query or fragment, so no credential can ride in the URL.
 */
class ServiceEndpoint private constructor(
    /** `https://host[:port]` or, for a development override only, `http://127.0.0.1[:port]` and the like. */
    val origin: String,
    /** True when the person at the phone chose a development server (debug builds only; the UI says so). */
    val isDevelopmentOverride: Boolean,
) {
    val isCleartext: Boolean get() = origin.startsWith("http://")

    override fun toString(): String = origin
    override fun equals(other: Any?): Boolean =
        other is ServiceEndpoint && other.origin == origin && other.isDevelopmentOverride == isDevelopmentOverride
    override fun hashCode(): Int = origin.hashCode() * 31 + isDevelopmentOverride.hashCode()

    companion object {
        /**
         * Hosts a development override may reach without TLS: the phone itself (`adb reverse tcp:8080 tcp:8080` forwards
         * it to the developer's computer over USB) and the Android emulator's alias for its host. The app's debug network
         * security config permits cleartext to exactly these names (src/developmentDebug/res/xml).
         */
        val DEVELOPMENT_CLEARTEXT_HOSTS: Set<String> = setOf("127.0.0.1", "localhost", "10.0.2.2")

        private val HOST = Regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")

        /** The build's configured service (the release base URL is a build setting, D24): HTTPS only. Null if invalid. */
        fun release(url: String): ServiceEndpoint? = parse(url, allowLoopbackCleartext = false)?.let { ServiceEndpoint(it, false) }

        /** A development server chosen explicitly on a debug build: HTTPS anywhere, HTTP to loopback only. */
        fun developmentOverride(url: String): ServiceEndpoint? =
            parse(url, allowLoopbackCleartext = true)?.let { ServiceEndpoint(it, true) }

        internal fun parse(raw: String, allowLoopbackCleartext: Boolean): String? {
            val text = raw.trim()
            if (text.isEmpty() || text.length > 200) return null
            val uri = try {
                URI(text)
            } catch (e: URISyntaxException) {
                return null
            }
            val scheme = uri.scheme?.lowercase(Locale.ROOT) ?: return null
            val host = uri.host?.lowercase(Locale.ROOT) ?: return null
            if (uri.rawUserInfo != null || uri.rawQuery != null || uri.rawFragment != null) return null
            val path = uri.rawPath ?: ""
            if (path != "" && path != "/") return null
            if (!HOST.matches(host)) return null
            val port = uri.port
            if (port != -1 && port !in 1..65535) return null
            val cleartextOk = allowLoopbackCleartext && host in DEVELOPMENT_CLEARTEXT_HOSTS
            when (scheme) {
                "https" -> Unit
                "http" -> if (!cleartextOk) return null
                else -> return null
            }
            return if (port == -1) "$scheme://$host" else "$scheme://$host:$port"
        }
    }
}

package com.example.simcompanion.account

import java.net.URI
import java.net.URISyntaxException
import java.util.Locale

/**
 * The account API's origin (ADR-0013 "Transport"). Code outside this module gets one of exactly two: [configured], the
 * build's HTTPS service address (the Gradle property `simcompanion.accountBaseUrl`, compiled into this module, see
 * account/build.gradle.kts), or [developmentServer], a server on the phone itself or the emulator's host
 * ([DEVELOPMENT_HOSTS]) that the person at a debug build's account screen switched on. No other address can be made
 * from outside the module. Only an origin is kept: scheme, host and port; no user info, path, query or fragment, so no
 * credential can ride in the URL.
 */
class ServiceEndpoint private constructor(
    /** `https://host[:port]` or, for a development server only, `http://127.0.0.1[:port]` and the like. */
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
         * The only hosts a development server may have: the phone itself (`adb reverse tcp:8080 tcp:8080` forwards it to
         * the developer's computer over USB) and the Android emulator's alias for its host. Plain HTTP is allowed to these
         * and nothing else; the app's debug network security config permits cleartext to exactly these names
         * (src/developmentDebug/res/xml, checked in the built APK by scripts/check-network-isolation.sh).
         */
        val DEVELOPMENT_HOSTS: Set<String> = setOf("127.0.0.1", "localhost", "10.0.2.2")
        internal val DEVELOPMENT_CLEARTEXT_HOSTS: Set<String> = DEVELOPMENT_HOSTS

        private val HOST = Regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$")

        /** The build's configured service (a build setting, D24): HTTPS only. Null when the build sets none. */
        fun configured(): ServiceEndpoint? = release(ConfiguredService.BASE_URL)

        /** A development server chosen on a debug build's account screen: HTTPS or HTTP, [DEVELOPMENT_HOSTS] only. */
        fun developmentServer(url: String): ServiceEndpoint? =
            parse(url, development = true)?.let { ServiceEndpoint(it, true) }

        /** Any HTTPS origin: this module's tests only (a TLS test needs one on 127.0.0.1); the app has [configured]. */
        internal fun release(url: String): ServiceEndpoint? = parse(url, development = false)?.let { ServiceEndpoint(it, false) }

        internal fun parse(raw: String, development: Boolean): String? {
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
            if (development && host !in DEVELOPMENT_HOSTS) return null
            val cleartextOk = development && host in DEVELOPMENT_CLEARTEXT_HOSTS
            when (scheme) {
                "https" -> Unit
                "http" -> if (!cleartextOk) return null
                else -> return null
            }
            return if (port == -1) "$scheme://$host" else "$scheme://$host:$port"
        }
    }
}

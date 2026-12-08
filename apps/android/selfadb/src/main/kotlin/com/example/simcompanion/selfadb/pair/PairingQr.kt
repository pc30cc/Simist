package com.example.simcompanion.selfadb.pair

import java.security.SecureRandom

/**
 * The QR the gateway shows so the phone's own Settings ("Wireless debugging" → "Pair device with QR code") starts its
 * pairing server for us. Format parsed by AOSP Settings `com.android.settings.wifi.dpp.AdbQrCode`:
 * `WIFI:T:ADB;S:<service name>;P:<password>;;` (ZXing Wi-Fi syntax; `\ ; , :` escaped with a backslash). Settings
 * then calls AdbManager.enablePairingByQrCode(name, password): adbd advertises `_adb-tls-pairing._tcp` with instance
 * name = <service name>, and we pair with <password> as the code.
 */
data class PairingQr(val serviceName: String, val password: String) {
    init {
        require(serviceName.isNotEmpty() && password.isNotEmpty())
    }

    val text: String get() = "WIFI:T:ADB;S:${escape(serviceName)};P:${escape(password)};;"

    companion object {
        const val SERVICE_PREFIX = "sc-"
        private const val ALPHABET = "abcdefghijkmnpqrstuvwxyzACDEFGHJKLMNPQRSTUVWXYZ23456789"

        /** A fresh random name and password (60 and 101 bits): one QR per pairing attempt. */
        fun random(random: SecureRandom = SecureRandom()): PairingQr =
            PairingQr(SERVICE_PREFIX + randomString(random, 10), randomString(random, 17))

        private fun randomString(random: SecureRandom, n: Int) =
            String(CharArray(n) { ALPHABET[random.nextInt(ALPHABET.length)] })

        private fun escape(s: String) = buildString {
            for (c in s) {
                if (c == '\\' || c == ';' || c == ',' || c == ':') append('\\')
                append(c)
            }
        }
    }
}

/** adbd's mDNS service types (adb_mdns.h). */
object AdbMdns {
    const val PAIRING_SERVICE = "_adb-tls-pairing._tcp"
    const val CONNECT_SERVICE = "_adb-tls-connect._tcp"
}

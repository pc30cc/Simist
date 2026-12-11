package com.example.simcompanion.callaudio

import java.net.InetAddress

/**
 * Picks **this phone's own** adbd service out of what mDNS found on the Wi-Fi network (CALL-AUDIO-2 §4 component 2).
 * Other phones on the same network advertise `_adb-tls-pairing._tcp` / `_adb-tls-connect._tcp` too; ours is the one
 * whose addresses are among this phone's own interface addresses. The app then connects over loopback to that port
 * (never to the advertised address: adb stays on this device, §5).
 */
object OwnAdbService {
    /** One resolved mDNS service: its instance name, port and the addresses it advertised. */
    data class Resolved(val name: String, val port: Int, val hosts: List<InetAddress>)

    /**
     * The port of the own service, or null when none is ours. Of several own entries (adbd re-advertises after a port
     * change, and the pairing dialog's service comes and goes), the one resolved **last** wins: [found] is in the
     * order the resolutions arrived.
     */
    fun pick(found: List<Resolved>, own: Set<InetAddress>): Int? =
        found.lastOrNull { r -> r.port in 1..65_535 && r.hosts.any { it in own } }?.port
}

package com.example.smart_er_demo

import java.net.URI

/** Only the fictional, trusted LAN or ADB loopback demo is supported. */
internal object DemoRelayAddress {
    fun valid(value: String): Boolean {
        val uri = try { URI(value) } catch (_: Exception) { return false }
        if (uri.scheme != "http" || uri.userInfo != null || uri.query != null || uri.fragment != null ||
            uri.port !in 1..65535 || (uri.path != "" && uri.path != "/")) return false
        val host = uri.host ?: return false
        if (host == "localhost") return true
        val octets = host.split('.').map { it.toIntOrNull() ?: return false }
        if (octets.size != 4 || octets.any { it !in 0..255 }) return false
        return octets[0] == 127 || octets[0] == 10 ||
            (octets[0] == 192 && octets[1] == 168) ||
            (octets[0] == 172 && octets[1] in 16..31)
    }
}

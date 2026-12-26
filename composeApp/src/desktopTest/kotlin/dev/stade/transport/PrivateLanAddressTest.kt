package dev.stade.transport

import java.net.InetAddress
import kotlin.test.Test
import kotlin.test.assertEquals

class PrivateLanAddressTest {
    @Test
    fun onlyPrivateIpv4AddressesEnterAnInvite() {
        val expected = mapOf(
            "10.0.0.5" to true, "172.16.0.1" to true, "172.31.255.254" to true, "192.168.1.20" to true,
            "172.15.0.1" to false, "172.32.0.1" to false, "172.217.17.14" to false, "8.8.8.8" to false,
            "127.0.0.1" to false, "169.254.1.1" to false, "fe80::1" to false
        )
        assertEquals(expected, expected.mapValues { isPrivateLanAddress(InetAddress.getByName(it.key)) })
    }
}

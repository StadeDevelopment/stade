package dev.stade.transport

internal class LinkNegotiationFailed(cause: Throwable? = null) :
    IllegalStateException("Could not establish LAN encryption. Update both devices and retry.", cause)

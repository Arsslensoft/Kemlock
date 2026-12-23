package com.kemlock.unified_push

import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

/**
 * What the person's distributor tells this app, through the connector. A message says to sync, or that a device
 * asks to sign in ([approvalUntil]); the second raises a notification when no Flutter engine runs to hear it
 * ([ApprovalRequestNotice]). Nothing is logged.
 */
class KemlockPushService : PushService() {
    private val endpoints by lazy { EndpointStore(PreferencesMemory(this)) }

    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        endpoints.set(endpoint.url, endpoint.pubKeySet?.let { EndpointKeys(it.pubKey, it.auth) })
        PushEvents.emit("endpoint")
    }

    override fun onMessage(message: PushMessage, instance: String) {
        val now = System.currentTimeMillis()
        val until = approvalUntil(message.content, message.decrypted, now)
        when {
            until == null -> PushEvents.emit("message", "sync")
            // With Dart listening, the app decides: it reads the request, or raises the same notice itself
            PushEvents.sink == null -> ApprovalRequestNotice.show(this, until - now)
            else -> PushEvents.emit("message", "approval")
        }
    }

    override fun onRegistrationFailed(reason: FailedReason, instance: String) {
        PushEvents.emit("failed", reason.name)
    }

    override fun onUnregistered(instance: String) {
        // The old distributor answering the end of its registration, while the person changes to another: the endpoint
        // now, or soon, is the new one's, and the end of the old registration is no news
        if (endpoints.changing()) return
        endpoints.clear()
        PushEvents.emit("unregistered")
    }
}

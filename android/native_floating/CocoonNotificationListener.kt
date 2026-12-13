package com.agentpad.workspace2

import android.app.Notification
import android.content.Context
import android.content.Intent
import android.provider.Settings
import android.service.notification.NotificationListenerService
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Reads active notifications only after Android grants notification-listener access. */
class CocoonNotificationListener : NotificationListenerService() {
    companion object {
        private val connectionLock = Any()
        private var listener: CocoonNotificationListener? = null
        private val connectionWaiters = mutableSetOf<CountDownLatch>()

        fun isAuthorized(context: Context): Boolean {
            val enabled = Settings.Secure.getString(
                context.contentResolver, "enabled_notification_listeners") ?: ""
            return enabled.split(":").any { it == context.packageName }
        }

        fun read(activity: MainActivity, limit: Int, includeOngoing: Boolean): String {
            require(limit > 0) { "Notification limit must be positive" }
            val ready = CountDownLatch(1)
            synchronized(connectionLock) {
                connectionWaiters.add(ready)
                if (listener != null) ready.countDown()
            }
            try {
                if (!isAuthorized(activity)) {
                    activity.runOnUiThread {
                        activity.startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    }
                }
                check(ready.await(60, TimeUnit.SECONDS)) {
                    "Notification access was not granted or its listener did not connect"
                }
                check(isAuthorized(activity)) { "Notification listener access is not authorized" }
                val connected = synchronized(connectionLock) { listener }
                    ?: error("The notification listener disconnected")
                val notifications = connected.activeNotifications
                    .filter { includeOngoing || !it.isOngoing }
                    .sortedByDescending { it.postTime }
                    .take(limit)
                    .map { entry ->
                        val extras = entry.notification.extras
                        val text = listOfNotNull(
                            extras.getCharSequence(Notification.EXTRA_TITLE)?.toString(),
                            extras.getCharSequence(Notification.EXTRA_TEXT)?.toString(),
                            extras.getCharSequence(Notification.EXTRA_BIG_TEXT)?.toString(),
                        ).distinct().joinToString("\n")
                        "· ${entry.packageName} | ${entry.postTime} | $text"
                    }
                val sb = StringBuilder("当前通知（${notifications.size}）：\n")
                notifications.forEach { sb.append(it).append('\n') }
                return sb.toString()
            } finally {
                synchronized(connectionLock) { connectionWaiters.remove(ready) }
            }
        }
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        synchronized(connectionLock) {
            listener = this
            connectionWaiters.forEach { it.countDown() }
        }
    }

    override fun onListenerDisconnected() {
        synchronized(connectionLock) { if (listener === this) listener = null }
        super.onListenerDisconnected()
    }

    override fun onDestroy() {
        synchronized(connectionLock) { if (listener === this) listener = null }
        super.onDestroy()
    }
}
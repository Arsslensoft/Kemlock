package com.arsslensoft.klavidor.unified_push

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import java.util.Locale

/**
 * The notice that a device asks to sign in, raised without Flutter: the push started the process, so no Dart runs.
 * It is the app's `PluginApprovalNotice` (lib/platform/reminders.dart), with the same channel and id, so the app
 * takes it back when the vault opens. Its text is fixed and names no device and no account, and a tap opens the
 * app, which asks for the unlock first.
 */
object ApprovalRequestNotice {
    private const val CHANNEL = "approval_requests"
    private const val ID = 0x4B01

    /** Shows the notice for [standsFor] milliseconds, as long as the request stands. */
    fun show(context: Context, standsFor: Long) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        val texts = inTheAppsLanguage(context)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val name = texts.getString(R.string.kemlock_approval_channel)
            // As the app's plugin makes it: the first to make a channel sets it for good
            val channel = NotificationChannel(CHANNEL, name, NotificationManager.IMPORTANCE_HIGH).apply { enableVibration(true) }
            manager.createNotificationChannel(channel)
            Notification.Builder(context, CHANNEL).setTimeoutAfter(standsFor)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH).setDefaults(Notification.DEFAULT_ALL)
        }
        // The app's own notification icon, which this library can only find by name
        val icon = context.resources.getIdentifier("ic_stat_key", "drawable", context.packageName)
        val body = texts.getString(R.string.kemlock_approval_body)
        builder
            .setSmallIcon(if (icon != 0) icon else context.applicationInfo.icon)
            .setContentTitle(texts.getString(R.string.kemlock_approval_title))
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            // A second request while the notice stands doesn't ring again
            .setOnlyAlertOnce(true)
        context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { open ->
            val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            builder.setContentIntent(PendingIntent.getActivity(context, ID, open, flags))
        }
        manager.notify(ID, builder.build())
    }

    /** [context] in the language chosen in the app (lib/i18n/messages.dart), English before a choice, as the app is. */
    private fun inTheAppsLanguage(context: Context): Context {
        val chosen = context.getSharedPreferences("CapacitorStorage", Context.MODE_PRIVATE).getString("backmycodes_locale", null)
        val configuration = Configuration(context.resources.configuration)
        configuration.setLocale(Locale.forLanguageTag(chosen ?: "en"))
        return context.createConfigurationContext(configuration)
    }
}

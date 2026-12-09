package dev.amaan.self_updater

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build

/**
 * Opens the app again after it updated itself ([SelfUpdaterPlugin]): Android stops the app to
 * replace it.
 *
 * Android may block an activity start from the background. So this also posts an
 * "<app> updated to <version>" notification (if notifications are allowed), which the app removes
 * when it opens. Updates from elsewhere (adb, a store, a manual install) don't set the flag, so
 * they don't reopen the app.
 *
 * Declared in this plugin's manifest for `MY_PACKAGE_REPLACED`.
 */
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (!Store.takeRelaunch(context)) return
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        notify(context, launch)
        runCatching { context.startActivity(launch) }
    }

    private fun notify(context: Context, launch: Intent) {
        if (Build.VERSION.SDK_INT < 26) return
        val nm = context.getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        if (!nm.areNotificationsEnabled()) return
        nm.createNotificationChannel(NotificationChannel(CHANNEL, "App updates", NotificationManager.IMPORTANCE_HIGH))
        val pm = context.packageManager
        val name = Store.appName(context) ?: pm.getApplicationLabel(context.applicationInfo).toString()
        val version = runCatching {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(context.packageName, 0).versionName
        }.getOrNull()
        val open = PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        nm.notify(
            NOTICE,
            Notification.Builder(context, CHANNEL)
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setContentTitle(if (version != null) "$name updated to $version" else "$name updated")
                .setContentText("Tap to open")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build(),
        )
    }

    internal companion object {
        private const val CHANNEL = "self_updater"
        private const val NOTICE = 4104

        fun clearNotice(context: Context) {
            context.getSystemService(NotificationManager::class.java)?.cancel(NOTICE)
        }
    }
}

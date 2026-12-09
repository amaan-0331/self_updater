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
import org.json.JSONObject

/**
 * Opens the app again after it updated itself ([SelfUpdaterPlugin]): Android stops the app to
 * replace it.
 *
 * Android may block an activity start from the background. So, if the app opted in
 * (`SelfUpdater.updatedNotification`), this also posts an "updated" notification, which the app
 * removes when it opens. Updates from elsewhere (adb, a store, a manual install) don't set the
 * flag, so they don't reopen the app.
 *
 * Declared in this plugin's manifest for `MY_PACKAGE_REPLACED`.
 */
class UpdatedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        if (!Store.takeRelaunch(context)) return
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        Store.notification(context)?.let { settings -> runCatching { notify(context, launch, settings) } }
        runCatching { context.startActivity(launch) }
    }

    private fun notify(context: Context, launch: Intent, s: JSONObject) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        if (!nm.areNotificationsEnabled()) return

        val pm = context.packageManager
        val name = Store.appName(context) ?: pm.getApplicationLabel(context.applicationInfo).toString()
        val version = runCatching {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(context.packageName, 0).versionName
        }.getOrNull() ?: ""
        fun fill(template: String) = template.replace("{app}", name).replace("{version}", version).trim()

        val banner = s.optBoolean("banner", true)
        val sound = s.optBoolean("sound", true)
        val vibrate = s.optBoolean("vibrate", true)
        val visibility = when (s.optString("lockScreen")) {
            "hideText" -> Notification.VISIBILITY_PRIVATE
            "hide" -> Notification.VISIBILITY_SECRET
            else -> Notification.VISIBILITY_PUBLIC
        }
        val channelId = s.optString("channelId", "self_updater")

        val builder = if (Build.VERSION.SDK_INT >= 26) {
            // Android uses these only when it first makes the channel; after that they're the person's.
            val importance = when {
                banner -> NotificationManager.IMPORTANCE_HIGH
                sound || vibrate -> NotificationManager.IMPORTANCE_DEFAULT
                else -> NotificationManager.IMPORTANCE_LOW
            }
            val channel = NotificationChannel(channelId, s.optString("channelName", "App updates"), importance).apply {
                string(s, "channelDescription")?.let { description = it }
                setShowBadge(s.optBoolean("badge", true))
                enableVibration(vibrate)
                if (!vibrate) vibrationPattern = null
                if (!sound) setSound(null, null)
            }
            nm.createNotificationChannel(channel)
            Notification.Builder(context, channelId)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
                .setPriority(if (banner) Notification.PRIORITY_HIGH else Notification.PRIORITY_DEFAULT)
                .setDefaults((if (sound) Notification.DEFAULT_SOUND else 0) or (if (vibrate) Notification.DEFAULT_VIBRATE else 0))
        }

        val icon = string(s, "icon")
            ?.let { context.resources.getIdentifier(it, "drawable", context.packageName) }
            ?.takeIf { it != 0 }
            ?: android.R.drawable.stat_sys_download_done
        val open = PendingIntent.getActivity(context, 0, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        builder
            .setSmallIcon(icon)
            .setContentTitle(fill(s.optString("title", "{app} updated to {version}")))
            .setContentIntent(open)
            .setAutoCancel(true)
            .setVisibility(visibility)
            .setCategory(Notification.CATEGORY_STATUS)
        string(s, "text")?.let(::fill)?.takeIf { it.isNotEmpty() }?.let { builder.setContentText(it) }
        if (s.has("color") && !s.isNull("color")) builder.setColor(s.getLong("color").toInt())
        nm.notify(NOTICE, builder.build())
    }

    /** A string setting, or null when it's missing or null (optString would give "null"). */
    private fun string(s: JSONObject, key: String): String? = if (s.isNull(key)) null else s.optString(key)

    internal companion object {
        private const val NOTICE = 4104

        fun clearNotice(context: Context) {
            context.getSystemService(NotificationManager::class.java)?.cancel(NOTICE)
        }
    }
}

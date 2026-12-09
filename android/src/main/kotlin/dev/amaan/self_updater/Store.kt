package dev.amaan.self_updater

import android.content.Context
import org.json.JSONObject

/**
 * What the updater remembers across the restart an update needs, in its own shared preferences.
 *
 * - The marker: what ran before an update this app started, so the next run can tell it was just
 *   updated (`SelfUpdater.justUpdated`). Taken (read and removed) by the next `load()`.
 * - The relaunch flag: set right before an APK install, so [UpdatedReceiver] reopens the app only
 *   after updates it installed itself.
 */
internal object Store {
    private const val PREFS = "self_updater"
    private const val MARKER_KIND = "marker_kind"
    private const val MARKER_AT = "marker_at"
    private const val MARKER_NAME = "marker_version_name"
    private const val MARKER_CODE = "marker_version_code"
    private const val MARKER_PATCH = "marker_patch"
    private const val RELAUNCH_SINCE = "relaunch_since"
    private const val APP_NAME = "app_name"
    private const val NOTIFICATION = "notification"

    private fun prefs(context: Context) = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun setMarker(context: Context, kind: String, versionName: String?, versionCode: Long, patch: Int?) {
        prefs(context).edit()
            .putString(MARKER_KIND, kind)
            .putLong(MARKER_AT, System.currentTimeMillis())
            .putString(MARKER_NAME, versionName)
            .putLong(MARKER_CODE, versionCode)
            .putInt(MARKER_PATCH, patch ?: -1)
            // Written now: the process is about to end.
            .commit()
    }

    fun takeMarker(context: Context): Map<String, Any?>? {
        val p = prefs(context)
        val kind = p.getString(MARKER_KIND, null) ?: return null
        val marker = mapOf(
            "kind" to kind,
            "at" to p.getLong(MARKER_AT, 0),
            "versionName" to p.getString(MARKER_NAME, null),
            "versionCode" to p.getLong(MARKER_CODE, 0),
            "patch" to p.getInt(MARKER_PATCH, -1).takeIf { it >= 0 },
        )
        p.edit().remove(MARKER_KIND).remove(MARKER_AT).remove(MARKER_NAME).remove(MARKER_CODE).remove(MARKER_PATCH).apply()
        return marker
    }

    /** [notification]: the Dart side's `UpdatedNotification.toMap()`, or null for none. */
    fun expectRelaunch(context: Context, appName: String?, notification: Map<String, Any?>?) {
        prefs(context).edit()
            .putLong(RELAUNCH_SINCE, System.currentTimeMillis())
            .putString(APP_NAME, appName)
            .putString(NOTIFICATION, notification?.let { JSONObject(it).toString() })
            .commit()
    }

    /** Whether an install this app started is what just replaced it; clears the flag. */
    fun takeRelaunch(context: Context): Boolean {
        val p = prefs(context)
        val since = p.getLong(RELAUNCH_SINCE, 0)
        p.edit().remove(RELAUNCH_SINCE).apply()
        // Only right after an update the app started (an install that failed leaves a stale flag).
        return since != 0L && System.currentTimeMillis() - since <= 30 * 60_000
    }

    fun appName(context: Context): String? = prefs(context).getString(APP_NAME, null)

    fun notification(context: Context): JSONObject? =
        prefs(context).getString(NOTIFICATION, null)?.let { runCatching { JSONObject(it) }.getOrNull() }
}

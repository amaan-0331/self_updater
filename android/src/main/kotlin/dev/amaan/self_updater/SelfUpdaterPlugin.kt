package dev.amaan.self_updater

import android.Manifest
import android.app.Activity
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import java.io.File

/**
 * Installs a newer APK of this app (downloaded by the Dart side from GitHub Releases) over it,
 * and restarts the app for Shorebird patches.
 *
 * The first self-update asks the person to confirm. After it the app is its own installer of
 * record, so later updates can go through without a prompt (USER_ACTION_NOT_REQUIRED, Android
 * 12+; the app must declare UPDATE_PACKAGES_WITHOUT_USER_ACTION). Android may still ask; then
 * its confirm screen is shown. After the install,
 * [UpdatedReceiver] opens the app again.
 *
 * Channel `self_updater`. Calls into Dart: `installStatus` {status, message}.
 */
class SelfUpdaterPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private var activity: Activity? = null
    private var activityBinding: ActivityPluginBinding? = null
    /** The `askNotifications` call waiting for the person's answer. */
    private var permissionResult: MethodChannel.Result? = null

    private val permissionListener = PluginRegistry.RequestPermissionsResultListener { code, _, grants ->
        if (code != NOTIFICATION_REQUEST) return@RequestPermissionsResultListener false
        permissionResult?.success(grants.isNotEmpty() && grants[0] == PackageManager.PERMISSION_GRANTED)
        permissionResult = null
        true
    }
    private var listening = false
    private val main = Handler(Looper.getMainLooper())

    private val pkg get() = context.packageName
    private val pm get() = context.packageManager
    private val statusAction get() = "$pkg.self_updater.INSTALL_STATUS"

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
            when (intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
                PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                    val confirm = if (Build.VERSION.SDK_INT >= 33) {
                        intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                    } else {
                        @Suppress("DEPRECATION")
                        intent.getParcelableExtra(Intent.EXTRA_INTENT)
                    }
                    if (confirm != null) (activity ?: context).startActivity(confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    report("confirm", null)
                }
                // Usually not seen: the system stops this process to replace the app.
                PackageInstaller.STATUS_SUCCESS -> report("installed", null)
                PackageInstaller.STATUS_FAILURE_ABORTED -> report("cancelled", message)
                else -> report("failed", message)
            }
        }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "self_updater")
        channel.setMethodCallHandler(this)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        if (listening) runCatching { context.unregisterReceiver(receiver) }
        listening = false
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        attach(binding)
        // The app is open, so the "updated" notification has done its job.
        UpdatedReceiver.clearNotice(context)
    }

    override fun onDetachedFromActivityForConfigChanges() = detach()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = attach(binding)

    override fun onDetachedFromActivity() = detach()

    private fun attach(binding: ActivityPluginBinding) {
        activity = binding.activity
        activityBinding = binding
        binding.addRequestPermissionsResultListener(permissionListener)
    }

    private fun detach() {
        activityBinding?.removeRequestPermissionsResultListener(permissionListener)
        activityBinding = null
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "info" -> result.success(info())
            "takeMarker" -> result.success(Store.takeMarker(context))
            "openInstallSettings" -> {
                if (Build.VERSION.SDK_INT >= 26) {
                    val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$pkg"))
                    (activity ?: context).startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                }
                result.success(null)
            }
            "askNotifications" -> {
                // For the "updated" notification. Answers whether notifications are allowed, once
                // the person has answered Android's dialog.
                val a = activity
                when {
                    Build.VERSION.SDK_INT < 33 || !declares(Manifest.permission.POST_NOTIFICATIONS) ->
                        result.success(notificationsEnabled())
                    a == null || a.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED ->
                        result.success(notificationsEnabled())
                    else -> {
                        permissionResult?.success(false)
                        permissionResult = result
                        a.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), NOTIFICATION_REQUEST)
                    }
                }
            }
            "install" -> {
                val path = call.argument<String>("path")!!
                val appName = call.argument<String>("appName")
                val patch = call.argument<Int>("patch")
                val notification = call.argument<Map<String, Any?>>("notification")
                listen()
                Thread {
                    val error = runCatching { install(File(path), appName, patch, notification) }.exceptionOrNull()
                    main.post {
                        if (error == null) result.success(null)
                        else result.error("install", error.message ?: error.toString(), null)
                    }
                }.start()
            }
            "restart" -> {
                // A Shorebird patch is loaded when the process starts, so start a fresh one.
                val me = packageInfo(0)
                Store.setMarker(context, "patch", me.versionName, versionCode(me), call.argument<Int>("patch"))
                val launch = pm.getLaunchIntentForPackage(pkg)
                if (launch == null) {
                    result.error("restart", "This app has no launcher activity to restart", null)
                    return
                }
                context.startActivity(Intent.makeRestartActivityTask(launch.component))
                Runtime.getRuntime().exit(0)
            }
            else -> result.notImplemented()
        }
    }

    private fun info(): Map<String, Any?> {
        val me = packageInfo(0)
        val installer = installer()
        return mapOf(
            "versionName" to me.versionName,
            "versionCode" to versionCode(me),
            "sdk" to Build.VERSION.SDK_INT,
            "installer" to installer,
            "installDeclared" to declares(Manifest.permission.REQUEST_INSTALL_PACKAGES),
            "canInstall" to (Build.VERSION.SDK_INT >= 26 && pm.canRequestPackageInstalls()),
            // True once the app has updated itself: later updates can skip the confirm screen.
            "selfInstalled" to (installer == pkg),
            "downloadDir" to File(context.cacheDir, "self_updater").apply { mkdirs() }.path,
        )
    }

    private fun installer(): String? = runCatching {
        if (Build.VERSION.SDK_INT >= 30) {
            pm.getInstallSourceInfo(pkg).installingPackageName
        } else {
            @Suppress("DEPRECATION")
            pm.getInstallerPackageName(pkg)
        }
    }.getOrNull()

    private fun notificationsEnabled(): Boolean =
        context.getSystemService(NotificationManager::class.java)?.areNotificationsEnabled() == true

    private fun declares(permission: String): Boolean =
        packageInfo(PackageManager.GET_PERMISSIONS).requestedPermissions?.contains(permission) == true

    /** Listens for the install session's result, in this engine only. */
    private fun listen() {
        if (listening) return
        val filter = IntentFilter(statusAction)
        if (Build.VERSION.SDK_INT >= 33) {
            context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("UnspecifiedRegisterReceiverFlag")
            context.registerReceiver(receiver, filter)
        }
        listening = true
    }

    private fun install(apk: File, appName: String?, patch: Int?, notification: Map<String, Any?>?) {
        check(Build.VERSION.SDK_INT >= 26) { "Android 8.0 or newer is needed to update this way" }
        check(apk.isFile) { "Download is missing" }
        val mine = verify(apk)
        val installer = pm.packageInstaller
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(pkg)
            setSize(apk.length())
            if (Build.VERSION.SDK_INT >= 31) setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
        }
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("base.apk", 0, apk.length()).use { out ->
                apk.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val status = PendingIntent.getBroadcast(context, id, Intent(statusAction).setPackage(pkg), flags)
            // The app is stopped to be replaced; UpdatedReceiver opens it again afterwards.
            Store.setMarker(context, "apk", mine.versionName, versionCode(mine), patch)
            Store.expectRelaunch(context, appName, notification)
            session.commit(status.intentSender)
        }
    }

    /**
     * Same app, newer, same signing key. Android checks the key too; this gives a clear message.
     * Returns what's installed now.
     */
    private fun verify(apk: File): PackageInfo {
        val flags = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            @Suppress("DEPRECATION")
            PackageManager.GET_SIGNATURES
        }
        val theirs = archiveInfo(apk, flags) ?: error("Download is not a valid APK")
        val mine = packageInfo(flags)
        check(theirs.packageName == pkg) { "APK is for ${theirs.packageName}, not $pkg" }
        check(versionCode(theirs) > versionCode(mine)) {
            "APK build ${versionCode(theirs)} is not newer than ${versionCode(mine)}"
        }
        val a = signers(mine)
        val b = signers(theirs)
        if (a != null && b != null) check(a == b) { "APK is signed with a different key" }
        return mine
    }

    private fun signers(info: PackageInfo): Set<Any>? = if (Build.VERSION.SDK_INT >= 28) {
        info.signingInfo?.apkContentsSigners?.toSet()
    } else {
        @Suppress("DEPRECATION")
        info.signatures?.toSet()
    }

    private fun packageInfo(flags: Int): PackageInfo = if (Build.VERSION.SDK_INT >= 33) {
        pm.getPackageInfo(pkg, PackageManager.PackageInfoFlags.of(flags.toLong()))
    } else {
        @Suppress("DEPRECATION")
        pm.getPackageInfo(pkg, flags)
    }

    private fun archiveInfo(apk: File, flags: Int): PackageInfo? = if (Build.VERSION.SDK_INT >= 33) {
        pm.getPackageArchiveInfo(apk.path, PackageManager.PackageInfoFlags.of(flags.toLong()))
    } else {
        @Suppress("DEPRECATION")
        pm.getPackageArchiveInfo(apk.path, flags)
    }

    private fun report(status: String, message: String?) {
        main.post { channel.invokeMethod("installStatus", mapOf("status" to status, "message" to message)) }
    }

    internal companion object {
        private const val NOTIFICATION_REQUEST = 4103

        fun versionCode(info: PackageInfo): Long = if (Build.VERSION.SDK_INT >= 28) {
            info.longVersionCode
        } else {
            @Suppress("DEPRECATION")
            info.versionCode.toLong()
        }
    }
}

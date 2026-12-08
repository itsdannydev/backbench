package com.backbench.app

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.media.AudioAttributes
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var multicastLock: WifiManager.MulticastLock? = null
    private var channel: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "backbench/net")
        channel = ch
        ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    // Many phones filter UDP broadcasts (used for "Rooms nearby")
                    // unless a multicast lock is held.
                    "acquireMulticastLock" -> {
                        val lock = multicastLock ?: (applicationContext
                            .getSystemService(Context.WIFI_SERVICE) as WifiManager)
                            .createMulticastLock("backbench")
                            .apply { setReferenceCounted(false) }
                        multicastLock = lock
                        if (!lock.isHeld) lock.acquire()
                        result.success(true)
                    }
                    "releaseMulticastLock" -> {
                        multicastLock?.let { if (it.isHeld) it.release() }
                        result.success(true)
                    }
                    // "Teacher's coming!" buzz: a pattern strong enough to notice.
                    "vibrate" -> {
                        val pattern = (call.argument<List<Int>>("pattern")
                            ?: listOf(0, 200, 100, 200, 100, 400))
                            .map { it.toLong() }.toLongArray()
                        val vibrator = if (Build.VERSION.SDK_INT >= 31) {
                            getSystemService(VibratorManager::class.java).defaultVibrator
                        } else {
                            @Suppress("DEPRECATION")
                            getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
                        }
                        val effect = if (Build.VERSION.SDK_INT >= 26)
                            VibrationEffect.createWaveform(pattern, -1) else null
                        // Tagged as a notification so it follows the phone's
                        // ring/vibrate mode rather than the "touch feedback" setting.
                        if (Build.VERSION.SDK_INT >= 33) {
                            vibrator.vibrate(effect!!, VibrationAttributes.createForUsage(
                                VibrationAttributes.USAGE_NOTIFICATION))
                        } else if (Build.VERSION.SDK_INT >= 26) {
                            @Suppress("DEPRECATION")
                            vibrator.vibrate(effect, AudioAttributes.Builder()
                                .setUsage(AudioAttributes.USAGE_NOTIFICATION_EVENT).build())
                        } else {
                            @Suppress("DEPRECATION")
                            vibrator.vibrate(pattern, -1)
                        }
                        result.success(null)
                    }
                    "moveToBack" -> {
                        moveTaskToBack(true)
                        result.success(null)
                    }
                    // ---- In-app updates ----
                    "appInfo" -> {
                        val info = ownPackageInfo()
                        result.success(mapOf(
                            "versionName" to (info.versionName ?: ""),
                            "versionCode" to versionCodeOf(info),
                            "abis" to Build.SUPPORTED_ABIS.toList(),
                        ))
                    }
                    "canInstallApks" -> {
                        result.success(Build.VERSION.SDK_INT < 26 ||
                            packageManager.canRequestPackageInstalls())
                    }
                    "openInstallSettings" -> {
                        if (Build.VERSION.SDK_INT >= 26) {
                            startActivity(Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")))
                        }
                        result.success(null)
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path == null) {
                            result.error("install", "No file", null)
                        } else {
                            // Copying ~20 MB: keep it off the UI thread.
                            Thread {
                                try {
                                    startInstall(File(path))
                                    runOnUiThread { result.success(null) }
                                } catch (e: Exception) {
                                    runOnUiThread {
                                        result.error("install", e.message ?: e.toString(), null)
                                    }
                                }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    @Suppress("DEPRECATION")
    private fun ownPackageInfo(): PackageInfo = packageManager.getPackageInfo(packageName, 0)

    @Suppress("DEPRECATION")
    private fun versionCodeOf(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    /// Streams the APK into an installer session. Android then sends us
    /// INSTALL_ACTION (see onNewIntent) asking the user to confirm.
    private fun startInstall(apk: File) {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        val sessionId = installer.createSession(params)
        val session = installer.openSession(sessionId)
        try {
            apk.inputStream().use { input ->
                session.openWrite("update.apk", 0, apk.length()).use { out ->
                    input.copyTo(out)
                    session.fsync(out)
                }
            }
            val intent = Intent(this, MainActivity::class.java).setAction(INSTALL_ACTION)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            // The installer adds the status extras, so the intent must be mutable.
            if (Build.VERSION.SDK_INT >= 31) flags = flags or PendingIntent.FLAG_MUTABLE
            val pending = PendingIntent.getActivity(this, 0, intent, flags)
            session.commit(pending.intentSender)
        } catch (e: Exception) {
            session.abandon()
            throw e
        } finally {
            session.close()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (intent.action != INSTALL_ACTION) return
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirm = confirmIntentOf(intent)
                if (confirm != null) {
                    startActivity(confirm)
                } else {
                    reportInstall(false, "Installer didn't open")
                }
            }
            // On success Android replaces and restarts the app.
            PackageInstaller.STATUS_SUCCESS -> {}
            PackageInstaller.STATUS_FAILURE_ABORTED -> reportInstall(true, null)
            else -> reportInstall(false,
                intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)
                    ?: "error $status")
        }
    }

    @Suppress("DEPRECATION")
    private fun confirmIntentOf(intent: Intent): Intent? =
        if (Build.VERSION.SDK_INT >= 33)
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        else intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)

    private fun reportInstall(aborted: Boolean, message: String?) {
        channel?.invokeMethod("installResult",
            mapOf("aborted" to aborted, "message" to message))
    }

    override fun onDestroy() {
        multicastLock?.let { if (it.isHeld) it.release() }
        super.onDestroy()
    }

    companion object {
        private const val INSTALL_ACTION = "com.backbench.app.INSTALL_STATUS"
    }
}

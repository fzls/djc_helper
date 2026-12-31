package com.djchelper.djc_helper_mobile

import android.Manifest
import android.app.ActivityManager
import android.app.ActivityOptions
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var oneKeyChannel: MethodChannel? = null
    private var nativeChannel: MethodChannel? = null
    private var pendingCallbackUrl: String? = null
    private var pendingScheduledRun: Boolean = false
    private var pendingScheduledRunId: String? = null
    private var pendingOpenRunHistoryId: String? = null

    companion object {
        const val ACTION_OPEN_RUN_HISTORY = "com.djchelper.action.OPEN_RUN_HISTORY"
        const val EXTRA_RUN_RECORD_ID = "djc_run_record_id"

        @Volatile
        private var stopRunListener: (() -> Unit)? = null

        fun dispatchStopRun() {
            val listener = stopRunListener ?: return
            Handler(Looper.getMainLooper()).post { listener() }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        oneKeyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.djchelper/onekey")
        oneKeyChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "getInitialCallbackUrl" -> {
                    val url = pendingCallbackUrl
                    pendingCallbackUrl = null
                    result.success(url)
                }
                else -> result.notImplemented()
            }
        }

        nativeChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.djchelper/native")
        nativeChannel?.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeScheduledRun" -> {
                    val value = pendingScheduledRun
                    pendingScheduledRun = false
                    result.success(value)
                }
                "consumeScheduledRunId" -> {
                    val value = pendingScheduledRunId
                    pendingScheduledRunId = null
                    result.success(value)
                }
                "consumeOpenRunHistory" -> {
                    val value = pendingOpenRunHistoryId
                    pendingOpenRunHistoryId = null
                    result.success(value)
                }
                "startForegroundService" -> {
                    stopRunListener = {
                        nativeChannel?.invokeMethod("onStopRequested", null)
                    }
                    val intent = Intent(this, DjcRunService::class.java)
                    ContextCompat.startForegroundService(this, intent)
                    result.success(true)
                }
                "stopForegroundService" -> {
                    stopService(Intent(this, DjcRunService::class.java))
                    result.success(true)
                }
                "updateRunNotification" -> {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    DjcRunService.updateNotification(
                        this,
                        args["title"] as? String ?: "DNF蚊子腿小助手正在运行",
                        args["text"] as? String ?: "",
                        args["shortText"] as? String ?: "运行中",
                        (args["progress"] as? Number)?.toInt() ?: 0,
                        (args["max"] as? Number)?.toInt() ?: 1000
                    )
                    result.success(true)
                }
                "markRunStopping" -> {
                    DjcRunService.markStopping(this)
                    result.success(true)
                }
                "finishRunService" -> {
                    val args = call.arguments as? Map<*, *> ?: emptyMap<String, Any>()
                    DjcRunService.finish(this, args)
                    result.success(true)
                }
                "installApk" -> {
                    val filepath = call.argument<String>("filepath") ?: ""
                    result.success(installApk(filepath))
                }
                "getSchedules" -> result.success(ScheduleScheduler.getSchedulesRaw(this))
                "saveSchedules" -> {
                    val json = call.argument<String>("json") ?: "[]"
                    result.success(ScheduleScheduler.saveSchedules(this, json))
                }
                "canScheduleExactAlarms" -> result.success(ScheduleScheduler.canScheduleExactAlarms(this))
                "openExactAlarmSettings" -> {
                    openExactAlarmSettings()
                    result.success(true)
                }
                "requestNotificationPermission" -> {
                    requestNotificationPermission()
                    result.success(hasNotificationPermission())
                }
                "hasNotificationPermission" -> result.success(hasNotificationPermission())
                "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())
                "requestIgnoreBatteryOptimizations" -> {
                    requestIgnoreBatteryOptimizations()
                    result.success(isIgnoringBatteryOptimizations())
                }
                "canDrawOverlays" -> result.success(canDrawOverlays())
                "openOverlaySettings" -> {
                    openOverlaySettings()
                    result.success(true)
                }
                "openBackgroundSettings" -> result.success(openBackgroundSettings())
                "moveTaskToBack" -> result.success(moveTaskToBack(true))
                "bringAppToFront" -> result.success(bringAppToFront())
                "isAccessibilityServiceEnabled" -> result.success(isAccessibilityServiceEnabled())
                "openAccessibilitySettings" -> {
                    openAccessibilitySettings()
                    result.success(true)
                }
                "enableConsentAutoClick" -> {
                    // Dart/Python 发起一键登录时打开自动点击「同意」的时间窗口；
                    // 服务未开启时返回 false，让上层提示用户去开启
                    val seconds = ((call.arguments as? Map<*, *>)?.get("seconds") as? Number)?.toInt() ?: 45
                    val enabled = isAccessibilityServiceEnabled()
                    if (enabled) DjcAutoClickService.enableWindow(seconds)
                    result.success(enabled)
                }
                "openNotificationSettings" -> result.success(openNotificationSettings())
                "openBatteryOptimizationSettings" -> result.success(openBatteryOptimizationSettings())
                "canInstallPackages" -> result.success(canInstallPackages())
                "getAndroidSdkInt" -> result.success(Build.VERSION.SDK_INT)
                "openDefaultLinksSettings" -> result.success(openDefaultLinksSettings())
                else -> result.notImplemented()
            }
        }

        if (isScheduledRunIntent(intent)) {
            pendingScheduledRun = true
            pendingScheduledRunId = intent?.getStringExtra(ScheduleScheduler.EXTRA_SCHEDULE_ID) ?: ""
            intent?.removeExtra(ScheduleScheduler.EXTRA_SCHEDULED_RUN)
            intent?.removeExtra(ScheduleScheduler.EXTRA_SCHEDULE_ID)
        }
        handleRunHistoryIntent(intent, notifyDart = false)
        // 闹钟是一次性的：触发后需要重新计算下一次时间；普通启动时也顺带补注册被系统清理的定时
        ScheduleScheduler.rescheduleAll(this)
        handleOneKeyCallbackIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (isScheduledRunIntent(intent)) {
            val scheduleId = intent.getStringExtra(ScheduleScheduler.EXTRA_SCHEDULE_ID) ?: ""
            intent.removeExtra(ScheduleScheduler.EXTRA_SCHEDULED_RUN)
            intent.removeExtra(ScheduleScheduler.EXTRA_SCHEDULE_ID)
            ScheduleScheduler.rescheduleAll(this)
            val channel = nativeChannel
            if (channel != null) {
                channel.invokeMethod("onScheduledRun", scheduleId)
            } else {
                pendingScheduledRun = true
                pendingScheduledRunId = scheduleId
            }
        }
        handleRunHistoryIntent(intent, notifyDart = true)
        handleOneKeyCallbackIntent(intent)
    }

    private fun handleRunHistoryIntent(intent: Intent?, notifyDart: Boolean) {
        if (intent == null || !intent.hasExtra(EXTRA_RUN_RECORD_ID)) return
        val recordId = intent.getStringExtra(EXTRA_RUN_RECORD_ID) ?: ""
        intent.removeExtra(EXTRA_RUN_RECORD_ID)
        pendingOpenRunHistoryId = recordId
        if (notifyDart) {
            nativeChannel?.invokeMethod("onOpenRunHistory", null)
        }
    }

    override fun onDestroy() {
        stopRunListener = null
        super.onDestroy()
    }

    private fun bringAppToFront(): Boolean {
        // 一键授权超时/失败时，手机 QQ 的授权页仍留在前台；把本 App 任务切回前台。
        // Android 14+ 后台启动 Activity 受 BAL 限制，需要创建 PendingIntent 时就声明
        // creator 允许后台启动（ALLOW_ALWAYS），再普通 send()；发送时不能临时设置该 mode。
        return try {
            val intent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP or
                        Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            val pendingIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                val mode = if (Build.VERSION.SDK_INT >= 36) {
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
                } else {
                    ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
                }
                val options = ActivityOptions.makeBasic()
                    .setPendingIntentCreatorBackgroundActivityStartMode(mode)
                    .toBundle()
                PendingIntent.getActivity(this, 4242, intent, flags, options)
            } else {
                PendingIntent.getActivity(this, 4242, intent, flags)
            }
            pendingIntent.send()
            Log.i("DjcNative", "bringAppToFront: pendingIntent sent")
            true
        } catch (e: Exception) {
            Log.w("DjcNative", "bringAppToFront: pendingIntent failed: $e")
            try {
                val direct = Intent(this, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                            Intent.FLAG_ACTIVITY_SINGLE_TOP or
                            Intent.FLAG_ACTIVITY_CLEAR_TOP or
                            Intent.FLAG_ACTIVITY_REORDER_TO_FRONT
                }
                startActivity(direct)
                Log.i("DjcNative", "bringAppToFront: startActivity fallback sent")
                true
            } catch (e2: Exception) {
                Log.w("DjcNative", "bringAppToFront: fallback failed: $e2")
                false
            }
        }
    }

    private fun isScheduledRunIntent(intent: Intent?): Boolean {
        return intent?.getBooleanExtra(ScheduleScheduler.EXTRA_SCHEDULED_RUN, false) == true
    }

    /** QQ 授权页自动点击的无障碍服务是否已开启 */
    private fun isAccessibilityServiceEnabled(): Boolean {
        return try {
            val enabled = Settings.Secure.getString(
                contentResolver,
                Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES
            ) ?: return false
            enabled.split(":").any {
                it.contains("$packageName", ignoreCase = true) &&
                        it.contains("DjcAutoClickService", ignoreCase = true)
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun openAccessibilitySettings() {
        try {
            startActivity(
                Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        } catch (_: Exception) {
            openBackgroundSettings()
        }
    }

    private fun handleOneKeyCallbackIntent(intent: Intent?) {
        val url = extractCallbackUrl(intent) ?: return
        val channel = oneKeyChannel
        if (channel != null) {
            channel.invokeMethod("onOneKeyCallback", url)
        } else {
            pendingCallbackUrl = url
        }
    }

    private fun extractCallbackUrl(intent: Intent?): String? {
        val data = intent?.data ?: return null
        if (data.scheme == "djcmobile") return data.toString()
        if (data.scheme == "https" && data.host == "ssl.ptlogin2.qq.com" && (data.path ?: "").startsWith("/jump")) {
            return data.toString()
        }
        return null
    }

    private fun hasNotificationPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return true
        return ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
    }

    private fun requestNotificationPermission() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && !hasNotificationPermission()) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 2001)
        }
    }

    private fun openExactAlarmSettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        try {
            val intent = Intent(
                Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } catch (_: Exception) {
            try {
                val fallback = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(fallback)
            } catch (_: Exception) {
            }
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            powerManager.isIgnoringBatteryOptimizations(packageName)
        } catch (_: Exception) {
            false
        }
    }

    private fun requestIgnoreBatteryOptimizations() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M || isIgnoringBatteryOptimizations()) return
        try {
            val intent = Intent(
                Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } catch (_: Exception) {
            try {
                val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(fallback)
            } catch (_: Exception) {
            }
        }
    }

    private fun canDrawOverlays(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
        return try {
            Settings.canDrawOverlays(this)
        } catch (_: Exception) {
            false
        }
    }

    private fun openOverlaySettings() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
        } catch (_: Exception) {
            openBackgroundSettings()
        }
    }

    private fun openNotificationSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (_: Exception) {
            openBackgroundSettings()
        }
    }

    private fun openBatteryOptimizationSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (_: Exception) {
            openBackgroundSettings()
        }
    }

    private fun openBackgroundSettings(): Boolean {
        return try {
            val details = Intent(
                Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(details)
            true
        } catch (_: Exception) {
            try {
                val fallback = Intent("miui.intent.action.APP_PERM_EDITOR").apply {
                    setClassName("com.miui.securitycenter", "com.miui.permcenter.permissions.PermissionsEditorActivity")
                    putExtra("extra_pkgname", packageName)
                    putExtra("extra_package_name", packageName)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun canInstallPackages(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return true
        return packageManager.canRequestPackageInstalls()
    }

    private fun openDefaultLinksSettings(): Boolean {
        return try {
            val intent = Intent(
                Settings.ACTION_APP_OPEN_BY_DEFAULT_SETTINGS,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (_: Exception) {
            try {
                val fallback = Intent(
                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:$packageName")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun installApk(filepath: String): Boolean {
        if (filepath.isEmpty()) return false
        val file = File(filepath)
        if (!file.exists()) return false
        if (!canInstallPackages()) {
            try {
                val settingsIntent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                startActivity(settingsIntent)
            } catch (_: Exception) {
            }
            return false
        }
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }
}

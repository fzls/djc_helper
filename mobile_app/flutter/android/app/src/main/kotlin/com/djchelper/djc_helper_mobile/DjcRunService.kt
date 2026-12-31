package com.djchelper.djc_helper_mobile

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * 运行期间的前台服务与通知：
 * - 运行中走 Android 16+ 标准实时通知（ProgressStyle + setRequestPromotedOngoing + 短状态文本），
 *   澎湃 OS 3/4 会提升进超级岛/焦点通知区；旧系统退化为带进度条的常驻通知；
 * - 结束后先在原位显示约 2.5 秒「完成」状态（岛上有结束态），再换成独立的结果通知（非常驻、可手动划掉）。
 */
class DjcRunService : Service() {
    companion object {
        const val CHANNEL_ID = "djc_helper_run"
        const val CHANNEL_RESULT_ID = "djc_helper_result"
        const val NOTIFICATION_ID = 1001
        const val RESULT_NOTIFICATION_ID = 1002
        const val ACTION_STOP = "com.djchelper.action.STOP_RUN_SERVICE"

        private const val COMPLETION_HOLD_MS = 2500L
        private const val STOP_TIMEOUT_MS = 5 * 60 * 1000L
        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        var isRunning: Boolean = false

        @Volatile
        private var instance: DjcRunService? = null

        /** 运行中刷新文案与进度（Dart 侧收到 Python 进度事件后调用） */
        fun updateNotification(
            context: Context,
            title: String,
            text: String,
            shortText: String,
            progress: Int,
            max: Int
        ) {
            mainHandler.post {
                instance?.applyUpdate(title, text, shortText, progress, max)
            }
        }

        /** 用户点停止或 App 内请求停止：通知先切换为「正在停止」，等运行收尾后再走 finish */
        fun markStopping(context: Context) {
            mainHandler.post { instance?.markStoppingInternal() }
        }

        /**
         * 结束运行：payload 见 Dart 侧 NativeBridge.finishRunService。
         * 服务还在时先展示完成态再移除常驻通知；无论服务状态如何，需要时都会投递可划掉的结果通知。
         */
        fun finish(context: Context, args: Map<*, *>) {
            val appContext = context.applicationContext
            val payload = FinishPayload.from(args)
            mainHandler.post {
                val svc = instance
                if (svc != null && svc.isForegroundActive()) {
                    svc.finishRun(payload)
                } else {
                    if (payload.notifyResult) {
                        mainHandler.postDelayed(
                            { postResultNotification(appContext, payload) },
                            COMPLETION_HOLD_MS
                        )
                    }
                }
            }
        }

        private data class FinishPayload(
            val notifyResult: Boolean,
            val title: String,
            val summary: String,
            val shortText: String,
            val recordId: String,
        ) {
            companion object {
                fun from(args: Map<*, *>): FinishPayload {
                    return FinishPayload(
                        notifyResult = args["notifyResult"] == true,
                        title = (args["title"] as? String)?.takeIf { it.isNotBlank() } ?: "运行完成",
                        summary = args["summary"] as? String ?: "",
                        shortText = (args["shortText"] as? String)?.takeIf { it.isNotBlank() } ?: "已完成",
                        recordId = args["recordId"] as? String ?: "",
                    )
                }
            }
        }

        private fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (manager.getNotificationChannel(CHANNEL_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "运行状态",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "小助手运行时的常驻通知，可在此停止当前运行"
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            }
            if (manager.getNotificationChannel(CHANNEL_RESULT_ID) == null) {
                val channel = NotificationChannel(
                    CHANNEL_RESULT_ID,
                    "运行结果",
                    NotificationManager.IMPORTANCE_DEFAULT
                ).apply {
                    description = "运行结束后显示的结果通知，需手动划掉"
                    setShowBadge(true)
                    setSound(null, null)
                    enableVibration(false)
                }
                manager.createNotificationChannel(channel)
            }
        }

        /** 结果通知：非常驻、不自动消失、不自动取消，需用户手动划掉；点击打开对应运行记录 */
        private fun postResultNotification(context: Context, payload: FinishPayload) {
            ensureChannels(context)
            val openIntent = Intent(context, MainActivity::class.java).apply {
                action = MainActivity.ACTION_OPEN_RUN_HISTORY
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                        Intent.FLAG_ACTIVITY_SINGLE_TOP or
                        Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(MainActivity.EXTRA_RUN_RECORD_ID, payload.recordId)
            }
            val requestCode = 2001 + (payload.recordId.hashCode() and 0x0fff)
            val contentPendingIntent = PendingIntent.getActivity(
                context,
                requestCode,
                openIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            val builder = NotificationCompat.Builder(context, CHANNEL_RESULT_ID)
                .setSmallIcon(R.drawable.ic_stat_djc)
                .setContentTitle(payload.title)
                .setContentText(payload.summary)
                .setStyle(NotificationCompat.BigTextStyle().bigText(payload.summary))
                .setAutoCancel(false)
                .setOngoing(false)
                .setOnlyAlertOnce(false)
                .setSilent(true)
                .setContentIntent(contentPendingIntent)
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            try {
                NotificationManagerCompat.from(context)
                    .notify(RESULT_NOTIFICATION_ID, builder.build())
            } catch (_: SecurityException) {
            }
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    private var wakeLock: PowerManager.WakeLock? = null
    private var title = "DNF蚊子腿小助手正在运行"
    private var text = "正在准备运行…"
    private var shortText = "准备中"
    private var progress = 0
    private var maxProgress = 1000
    private var startedAt = System.currentTimeMillis()
    private var completed = false
    private var stopping = false
    private var runGeneration = 0
    private var holdRemovalRunnable: Runnable? = null
    private var stopTimeoutRunnable: Runnable? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
        ensureChannels(this)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) {
            markStoppingInternal()
            MainActivity.dispatchStopRun()
            return START_NOT_STICKY
        }
        // 新一轮运行：取消上一轮完成态的延迟移除
        holdRemovalRunnable?.let { handler.removeCallbacks(it) }
        holdRemovalRunnable = null
        stopTimeoutRunnable?.let { handler.removeCallbacks(it) }
        stopTimeoutRunnable = null
        runGeneration += 1
        completed = false
        stopping = false
        title = "DNF蚊子腿小助手正在运行"
        text = "正在准备运行…"
        shortText = "准备中"
        progress = 0
        maxProgress = 1000
        startedAt = System.currentTimeMillis()
        val notification = buildRunNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        acquireWakeLock()
        isRunning = true
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        holdRemovalRunnable?.let { handler.removeCallbacks(it) }
        holdRemovalRunnable = null
        stopTimeoutRunnable?.let { handler.removeCallbacks(it) }
        stopTimeoutRunnable = null
        releaseWakeLock()
        isRunning = false
        if (instance === this) instance = null
        super.onDestroy()
    }

    private fun isForegroundActive(): Boolean = isRunning && !completed && instance === this

    private fun applyUpdate(
        newTitle: String,
        newText: String,
        newShortText: String,
        newProgress: Int,
        newMax: Int
    ) {
        if (!isRunning || completed || stopping) return
        if (newTitle.isNotBlank()) title = newTitle
        text = newText.ifBlank { text }
        shortText = newShortText.ifBlank { shortText }
        maxProgress = newMax.coerceAtLeast(1)
        progress = newProgress.coerceIn(0, maxProgress)
        notifyRun()
    }

    private fun markStoppingInternal() {
        if (completed || !isRunning) return
        stopping = true
        title = "正在停止运行…"
        text = "已请求停止，等待当前活动结束后停止"
        shortText = "正在停止"
        notifyRun()
        scheduleStopTimeout()
    }

    private fun finishRun(payload: FinishPayload) {
        holdRemovalRunnable?.let { handler.removeCallbacks(it) }
        holdRemovalRunnable = null
        stopTimeoutRunnable?.let { handler.removeCallbacks(it) }
        stopTimeoutRunnable = null
        releaseWakeLock()
        completed = true
        stopping = false
        title = payload.title
        text = payload.summary
        shortText = payload.shortText.ifBlank { "已完成" }
        progress = maxProgress
        notifyRun()

        val appContext = applicationContext
        if (payload.notifyResult) {
            // 等完成态在岛/通知栏展示一小会儿，再换成独立的结果通知，避免两条同名通知同时出现
            mainHandler.postDelayed(
                { postResultNotification(appContext, payload) },
                COMPLETION_HOLD_MS
            )
        }
        val generation = runGeneration
        val removeRunnable = Runnable {
            if (generation != runGeneration) return@Runnable
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            isRunning = false
            stopSelf()
        }
        holdRemovalRunnable = removeRunnable
        handler.postDelayed(removeRunnable, COMPLETION_HOLD_MS)
    }

    private fun scheduleStopTimeout() {
        stopTimeoutRunnable?.let { handler.removeCallbacks(it) }
        val generation = runGeneration
        val runnable = Runnable {
            if (generation != runGeneration || completed) return@Runnable
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            isRunning = false
            stopSelf()
        }
        stopTimeoutRunnable = runnable
        handler.postDelayed(runnable, STOP_TIMEOUT_MS)
    }

    private fun notifyRun() {
        try {
            NotificationManagerCompat.from(this).notify(NOTIFICATION_ID, buildRunNotification())
        } catch (_: SecurityException) {
        }
    }

    private fun buildRunNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(
            this,
            1002,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stopIntent = Intent(this, DjcRunService::class.java).apply {
            action = ACTION_STOP
        }
        val stopPendingIntent = PendingIntent.getService(
            this,
            1003,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_djc)
            .setContentTitle(title)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentPendingIntent)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setShowWhen(!completed)
            .setWhen(startedAt)
            .setUsesChronometer(!completed)

        if (Build.VERSION.SDK_INT >= 36) {
            // Android 16+ 标准实时通知：系统可提升到状态栏胶囊/锁屏顶部，澎湃 OS 3+ 进超级岛
            builder.setShortCriticalText(shortText.take(14))
            builder.setRequestPromotedOngoing(true)
            val safeMax = maxProgress.coerceAtLeast(1)
            val style = NotificationCompat.ProgressStyle()
                .setProgressSegments(
                    listOf(NotificationCompat.ProgressStyle.Segment(safeMax))
                )
                .setProgress(progress.coerceIn(0, safeMax))
                .setProgressIndeterminate(false)
                .setStyledByProgress(false)
            builder.setStyle(style)
        } else {
            builder.setStyle(NotificationCompat.BigTextStyle().bigText(text))
            if (!completed) {
                builder.setProgress(
                    maxProgress.coerceAtLeast(1),
                    progress.coerceIn(0, maxProgress.coerceAtLeast(1)),
                    false
                )
            }
        }
        if (!completed && !stopping) {
            builder.addAction(0, "停止", stopPendingIntent)
        }
        return builder.build()
    }

    private fun acquireWakeLock() {
        if (wakeLock == null) {
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = powerManager.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "djc_helper:run"
            ).apply {
                setReferenceCounted(false)
            }
        }
        wakeLock?.acquire(10 * 60 * 60 * 1000L)
    }

    private fun releaseWakeLock() {
        val lock = wakeLock
        if (lock != null && lock.isHeld) {
            lock.release()
        }
    }
}

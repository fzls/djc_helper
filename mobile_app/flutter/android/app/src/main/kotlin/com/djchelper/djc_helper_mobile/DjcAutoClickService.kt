package com.djchelper.djc_helper_mobile

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * QQ 授权页「同意」自动点击服务（对齐 PC 版自动授权体验）。
 *
 * 工作方式：
 * - 仅当 Dart/Python 发起一键登录时，通过 [enableWindow] 打开约 45 秒的时间窗口；
 *   窗口外收到任何事件都直接忽略，不会读取或点击任何界面。
 * - 窗口内监听手机 QQ（com.tencent.mobileqq）的授权页
 *   [QuickLoginAuthorityActivity]（com.tencent.open.agent）出现与内容变化事件，
 *   精确匹配文本为「同意」的可点击节点并点击（真机节点 text/contentDescription 均为「同意」，
 *   该页另有「取消/切换账号」按钮，必须精确匹配避免误点）。
 * - 服务配置限制 packageNames=com.tencent.mobileqq，不接收其他应用的事件；
 *   不收集、不存储任何屏幕内容。
 */
class DjcAutoClickService : AccessibilityService() {

    companion object {
        const val TAG = "DjcAutoClick"
        private const val QQ_PACKAGE = "com.tencent.mobileqq"
        private const val AUTH_ACTIVITY_HINT = "QuickLoginAuthority"

        /** 允许自动点击「同意」的截止时间戳；仅在发起一键登录时设置 */
        @Volatile
        var consentWindowUntil: Long = 0L
            private set

        /** 打开自动点击时间窗口；由 MainActivity 通道在一键登录发起时调用 */
        fun enableWindow(seconds: Int) {
            val safe = seconds.coerceIn(10, 120)
            consentWindowUntil = System.currentTimeMillis() + safe * 1000L
            Log.i(TAG, "consent auto-click window enabled for ${safe}s")
        }
    }

    private val handler = Handler(Looper.getMainLooper())
    /** 检测到授权页后的内容等待窗口（页面按钮可能晚于窗口切换渲染） */
    private var authPageActiveUntil = 0L
    private var lastClickAt = 0L
    private var retryScheduled = false

    private val retryRunnable = object : Runnable {
        override fun run() {
            retryScheduled = false
            if (tryClickConsent()) return
            val now = System.currentTimeMillis()
            if (now > consentWindowUntil || now > authPageActiveUntil) return
            // 页面渲染较慢时按 400ms 节奏重试，最多约 15 次（~6s）
            if (retryCount < 15) {
                retryCount++
                retryScheduled = true
                handler.postDelayed(this, 400)
            }
        }
    }
    private var retryCount = 0

    override fun onServiceConnected() {
        super.onServiceConnected()
        Log.i(TAG, "service connected (qq auth consent auto-click)")
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val now = System.currentTimeMillis()
        // 时间窗口外不处理任何事件
        if (now > consentWindowUntil) return
        if (event.packageName?.toString() != QQ_PACKAGE) return

        when (event.eventType) {
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> {
                val cls = event.className?.toString() ?: return
                if (!cls.contains(AUTH_ACTIVITY_HINT)) return
                Log.i(TAG, "auth page detected: $cls")
                authPageActiveUntil = now + 8000
                retryCount = 0
                if (!tryClickConsent() && !retryScheduled) {
                    retryScheduled = true
                    handler.postDelayed(retryRunnable, 400)
                }
            }
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> {
                // 授权页内容逐步渲染（按钮就绪）；仍在授权页等待窗口内时安排一次重试
                if (now >= authPageActiveUntil) return
                if (now - lastClickAt < 1200) return
                if (!retryScheduled) {
                    retryCount = retryCount.coerceAtMost(10)
                    retryScheduled = true
                    handler.postDelayed(retryRunnable, 200)
                }
            }
        }
    }

    /** 在当前活动窗口中精确查找文本为「同意」的可点击节点并点击；成功返回 true */
    private fun tryClickConsent(): Boolean {
        val now = System.currentTimeMillis()
        if (now > consentWindowUntil || now > authPageActiveUntil) return false
        if (now - lastClickAt < 1200) return true // 刚点过，视为处理中
        val root = rootInActiveWindow ?: return false
        if (root.packageName != QQ_PACKAGE) return false
        val candidates = root.findAccessibilityNodeInfosByText("同意") ?: return false
        for (node in candidates) {
            val text = node.text?.toString() ?: ""
            val desc = node.contentDescription?.toString() ?: ""
            // 精确匹配「同意」，避免误点包含「同意」字样的其他控件
            if (text != "同意" && desc != "同意") continue
            // 节点本身不可点时沿父链找可点击祖先（兜底）
            var target: AccessibilityNodeInfo? = node
            var hops = 0
            while (target != null && !target.isClickable && hops < 5) {
                target = target.parent
                hops++
            }
            val clickable = target?.takeIf { it.isClickable } ?: node
            if (clickable.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                lastClickAt = now
                authPageActiveUntil = 0 // 点击后页面会自行跳转，停止后续重试
                Log.i(TAG, "consent button clicked")
                return true
            }
        }
        return false
    }

    override fun onInterrupt() {
        // 无需处理
    }
}

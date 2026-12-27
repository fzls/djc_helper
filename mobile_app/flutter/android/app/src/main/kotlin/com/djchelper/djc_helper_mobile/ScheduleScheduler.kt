package com.djchelper.djc_helper_mobile

import android.app.ActivityOptions
import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar

object ScheduleScheduler {
    private const val PREFS_NAME = "djc_helper_schedules"
    private const val KEY_SCHEDULES = "schedules_json"

    const val EXTRA_SCHEDULED_RUN = "djc_scheduled_run"
    const val EXTRA_SCHEDULE_ID = "djc_schedule_id"
    const val ACTION_SCHEDULED_RUN = "com.djchelper.action.SCHEDULED_RUN"

    fun getSchedulesRaw(context: Context): String {
        return context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .getString(KEY_SCHEDULES, "[]") ?: "[]"
    }

    fun canScheduleExactAlarms(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        return alarmManager.canScheduleExactAlarms()
    }

    fun saveSchedules(context: Context, json: String): Boolean {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val oldRaw = prefs.getString(KEY_SCHEDULES, "[]") ?: "[]"
        cancelSchedules(context, parseSchedules(oldRaw))
        prefs.edit().putString(KEY_SCHEDULES, json).apply()
        val schedules = parseSchedules(json)
        val exactGranted = canScheduleExactAlarms(context)
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        for (item in schedules) {
            if (!item.optBoolean("enabled", true)) continue
            val id = item.optString("id", "")
            if (id.isEmpty()) continue
            val hour = item.optInt("hour", -1)
            val minute = item.optInt("minute", -1)
            if (hour !in 0..23 || minute !in 0..59) continue
            val weekdays = mutableSetOf<Int>()
            val arr = item.optJSONArray("weekdays")
            if (arr != null) {
                for (i in 0 until arr.length()) {
                    weekdays.add(arr.optInt(i, 0))
                }
            }
            val triggerAt = nextTriggerAt(hour, minute, weekdays)
            val pendingIntent = buildPendingIntent(context, id)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && !exactGranted) {
                    alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent)
                } else {
                    alarmManager.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent)
                }
            } catch (_: SecurityException) {
                alarmManager.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAt, pendingIntent)
            }
        }
        return exactGranted
    }

    fun rescheduleAll(context: Context) {
        val raw = getSchedulesRaw(context)
        saveSchedules(context, raw)
    }

    private fun parseSchedules(json: String): List<JSONObject> {
        return try {
            val arr = JSONArray(json)
            val result = ArrayList<JSONObject>()
            for (i in 0 until arr.length()) {
                val obj = arr.optJSONObject(i)
                if (obj != null) result.add(obj)
            }
            result
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun buildPendingIntent(context: Context, id: String): PendingIntent {
        val intent = Intent(context, MainActivity::class.java).apply {
            action = ACTION_SCHEDULED_RUN
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_SCHEDULED_RUN, true)
            putExtra(EXTRA_SCHEDULE_ID, id)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            // Android 14+ 默认阻止后台通过 PendingIntent 启动 Activity；
            // 定时任务需要显式声明创建者允许后台启动（Android 16+ 使用 ALLOW_ALWAYS）
            val mode = if (Build.VERSION.SDK_INT >= 36) {
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOW_ALWAYS
            } else {
                ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED
            }
            val options = ActivityOptions.makeBasic()
                .setPendingIntentCreatorBackgroundActivityStartMode(mode)
            return PendingIntent.getActivity(
                context,
                requestCodeFor(id),
                intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                options.toBundle()
            )
        }
        return PendingIntent.getActivity(
            context,
            requestCodeFor(id),
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun cancelSchedules(context: Context, schedules: List<JSONObject>) {
        val alarmManager = context.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        for (item in schedules) {
            val id = item.optString("id", "")
            if (id.isEmpty()) continue
            val intent = Intent(context, MainActivity::class.java).apply {
                action = ACTION_SCHEDULED_RUN
                putExtra(EXTRA_SCHEDULED_RUN, true)
                putExtra(EXTRA_SCHEDULE_ID, id)
            }
            val pendingIntent = PendingIntent.getActivity(
                context,
                requestCodeFor(id),
                intent,
                PendingIntent.FLAG_NO_CREATE or PendingIntent.FLAG_IMMUTABLE
            )
            if (pendingIntent != null) {
                alarmManager.cancel(pendingIntent)
                pendingIntent.cancel()
            }
        }
    }

    private fun requestCodeFor(id: String): Int = id.hashCode() and 0x7fffffff

    private fun nextTriggerAt(hour: Int, minute: Int, weekdays: Set<Int>): Long {
        val now = Calendar.getInstance()
        for (offset in 0..8) {
            val candidate = Calendar.getInstance().apply {
                timeInMillis = now.timeInMillis
                add(Calendar.DAY_OF_YEAR, offset)
                set(Calendar.HOUR_OF_DAY, hour)
                set(Calendar.MINUTE, minute)
                set(Calendar.SECOND, 0)
                set(Calendar.MILLISECOND, 0)
            }
            if (!candidate.after(now)) continue
            val calWeekday = candidate.get(Calendar.DAY_OF_WEEK)
            val weekday = if (calWeekday == Calendar.SUNDAY) 7 else calWeekday - 1
            if (weekdays.isEmpty() || weekdays.contains(weekday)) {
                return candidate.timeInMillis
            }
        }
        return now.timeInMillis + 60 * 1000L
    }
}

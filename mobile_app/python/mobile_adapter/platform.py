"""平台函数替换、日志/stdout 转发与敏感信息脱敏。"""

from __future__ import annotations

import os
import re
import sys
import tempfile
from typing import Any

from .bridge import call


def _atomic_write_text(path: str, text: str, encoding: str = "utf-8") -> None:
    directory = os.path.dirname(path) or "."
    os.makedirs(directory, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".tmp_", dir=directory)
    try:
        with os.fdopen(fd, "w", encoding=encoding) as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            try:
                os.remove(tmp)
            except OSError:
                pass


_SENSITIVE_PATTERNS = [
    # NOTE: 允许 key 与 value 之间夹带 ANSI 转义，且 value 不吞掉随后的重置码（keep_ansi=True 时仍能正确脱敏并保留配色）
    re.compile(
        r"(?i)((?:\"|')?(?:skey|p_skey|apps_p_skey|password|access_token|qc_k)(?:\"|')?\s*[:=]\s*(?:\x1b\[[0-9;]*m)*)[\"']?[^&;,}\s\"'\x1b]+"
    ),
    re.compile(r"(?i)(cookies?\s*=\s*)\{[^}]*\}"),
]
_ANSI_PATTERN = re.compile(r"\x1b\[[0-9;]*m")


class MobileExit(Exception):
    """替代 PC 的 pause_and_exit / sys.exit，避免杀死内嵌 Python 运行时。"""


def strip_ansi(text: str) -> str:
    return _ANSI_PATTERN.sub("", text)


def get_mobile_platform_name() -> str:
    """读取 Flutter 传入的运行平台，返回 Android / iOS；未设置或未知时返回空字符串。"""
    raw = os.environ.get("DJC_MOBILE_PLATFORM", "").strip().lower()
    if raw == "android":
        return "Android"
    if raw in ("ios", "iphone", "ipad"):
        return "iOS"
    return ""


def sanitize(text: str, keep_ansi: bool = False) -> str:
    """脱敏。日志通道 keep_ansi=True 以保留 color()/colorlog 的颜色；弹窗等纯文本场景默认去掉 ANSI。"""
    if not keep_ansi:
        text = strip_ansi(text)
    for pat in _SENSITIVE_PATTERNS:
        text = pat.sub(lambda m: m.group(1) + "***", text)
    return text


def _emit_log(level: str, text: str, formatted: bool = False) -> None:
    try:
        call(
            "runtime.log",
            {"level": level, "text": sanitize(text, keep_ansi=True), "formatted": formatted},
            timeout=10,
        )
    except Exception:
        pass


def _emit_print(text: str) -> None:
    try:
        call("runtime.print", {"text": sanitize(text, keep_ansi=True)}, timeout=10)
    except Exception:
        pass


class _BridgeLogHandler:
    """把 root logger 记录按 PC 控制台同款格式（含 ANSI 颜色）转发到 Flutter 日志页。"""

    def __init__(self) -> None:
        import logging

        self._formatter: Any = None
        self._handler = logging.Handler()
        self._handler.emit = self.emit  # type: ignore[method-assign]
        self._handler.setLevel(logging.INFO)

    def _get_formatter(self) -> Any:
        if self._formatter is None:
            # 与 PC log.py 的 consoleHandler 共用同一个 ColoredFormatter：
            # 时间/文件名/函数名/行号的紫色前缀 + 按日志级别着色 + 消息内 color() 的 ANSI 颜色
            from log import consoleLogFormatter

            self._formatter = consoleLogFormatter
        return self._formatter

    def emit(self, record: Any) -> None:
        try:
            fmt = self._get_formatter()
            if fmt is not None:
                _emit_log(record.levelname, fmt.format(record), formatted=True)
            else:
                _emit_log(record.levelname, record.getMessage())
        except Exception:
            try:
                _emit_log(record.levelname, record.getMessage())
            except Exception:
                pass

    def install(self) -> None:
        import logging

        logging.getLogger().addHandler(self._handler)


class _BridgeStdout:
    def __init__(self, stream: Any):
        self._stream = stream
        self._buf = ""

    def write(self, s: str) -> int:
        try:
            # 回显给底层 stderr/stdout 时去掉 ANSI，避免在 logcat 中显示为乱码转义序列
            self._stream.write(sanitize(s))
        except Exception:
            pass
        # 保留 PC 的 \r 刷新语义，但对 Flutter 侧做按行/按段节流
        self._buf += s
        if "\n" in self._buf or "\r" in self._buf:
            parts = re.split(r"[\r\n]+", self._buf)
            for part in parts[:-1]:
                if part.strip():
                    _emit_print(part.strip())
            self._buf = parts[-1]
        return len(s)

    def flush(self) -> None:
        if self._buf.strip():
            _emit_print(self._buf.strip())
        self._buf = ""
        try:
            self._stream.flush()
        except Exception:
            pass

    def isatty(self) -> bool:
        return False

    def fileno(self) -> int:
        return self._stream.fileno()


def patch_util_platform_funcs(util: Any) -> None:
    def message_box(
        msg: str,
        title: str = "",
        print_log: bool = True,
        icon: Any = None,
        open_url: str = "",
        show_once: bool = False,
        follow_flag_file: bool = True,
        color_name: str = "bold_cyan",
        open_image: str = "",
        show_once_daily: bool = False,
        use_qt_messagebox: bool = False,
        call_from_async: bool = False,
        show_once_monthly: bool = False,
        show_once_weekly: bool = False,
        do_not_show_message_box: bool = False,
    ) -> None:
        # 对齐 PC util.message_box 的弹窗规则：show_once/daily/weekly/monthly、.no_message_box 标记文件、do_not_show_message_box
        log_message = f"{title}\n{msg}".replace("\n\n", "\n")
        if open_url != "" and open_url not in log_message:
            log_message = log_message + f"\n\n需打开的网页链接为：{open_url}"
        if print_log:
            _emit_log("WARNING", log_message)

        show_message_box = True
        if show_once or show_once_daily or show_once_weekly or show_once_monthly:
            from first_run import is_daily_first_run, is_first_run, is_monthly_first_run, is_weekly_first_run

            if show_once and not is_first_run(f"message_box_{title}"):
                show_message_box = False
            if show_once_daily and not is_daily_first_run(f"daily_message_box_{title}"):
                show_message_box = False
            if show_once_monthly and not is_monthly_first_run(f"monthly_message_box_{title}"):
                show_message_box = False
            if show_once_weekly and not is_weekly_first_run(f"weekly_message_box_{title}"):
                show_message_box = False
        if follow_flag_file and util.exists_flag_file(".no_message_box"):
            show_message_box = False
        if do_not_show_message_box:
            show_message_box = False
        if not show_message_box:
            return

        alert_text = str(msg)
        if open_url != "" and open_url not in alert_text:
            alert_text = alert_text + f"\n\n需打开的网页链接为：{open_url}"
        try:
            call("ui.alert", {"title": title, "text": sanitize(alert_text)}, timeout=600)
        except Exception:
            pass

    def async_message_box(msg: str, title: str = "", *args, **kwargs) -> None:
        message_box(msg, title, *args, **kwargs)

    def pause(*args, **kwargs) -> None:
        pass

    def pause_and_exit(code: int = -1) -> None:
        raise MobileExit(f"PC 流程要求退出(code={code})")

    def get_screen_size() -> tuple[int, int]:
        return (1080, 2400)

    def change_title(*args, **kwargs) -> None:
        pass

    util.message_box = message_box
    util.async_message_box = async_message_box
    util.pause = pause
    util.pause_and_exit = pause_and_exit
    util.get_screen_size = get_screen_size
    util.change_title = change_title
    util.is_windows = lambda: False
    # 按 PC 打包版口径校验付费资格：移动端以 main.py 启动，sys.argv[0] 以 .py 结尾会让 run_from_src() 返回 True，
    # 导致 BuyInfo.is_active() 及其它付费判定被当成“源码运行”而全部放行；这里显式关闭该豁免。
    util.run_from_src = lambda: False

    def show_head_line(msg, msg_color="", max_line_content_width=80, min_line_printed_width=80):
        """移动端不打印 PC 的 ┌─┐ 框线字符，改发分节标题给 Flutter 渲染标题条。"""
        try:
            title = strip_ansi(str(msg)).strip()
            if title:
                call("runtime.section", {"title": title}, timeout=5)
        except Exception:  # noqa: BLE001
            pass

    util.show_head_line = show_head_line


def patch_usage_count(usage_count: Any) -> None:
    """恢复移动端统计上报：GA4 继续走 PC 的 increase_counter；LeanCloud 计数改用 REST API 实现，
    避免引入 leancloud SDK 依赖的 gevent 等原生扩展（Android/iOS 不可用）。"""
    import json

    import requests

    base_url = f"{usage_count.LEAN_CLOUD_SERVER_ADDR}/1.1/classes/CounterClass"
    headers = {
        "X-LC-Id": usage_count.LEAN_CLOUD_APP_ID,
        "X-LC-Key": usage_count.LEAN_CLOUD_APP_KEY,
        "Content-Type": "application/json",
    }

    def _get_or_create(name: str, time_period: str) -> dict:
        where = json.dumps({"name": str(name), "time_period": str(time_period)}, ensure_ascii=False)
        res = requests.get(base_url, params={"where": where, "limit": 1}, headers=headers, timeout=10)
        res.raise_for_status()
        results = res.json().get("results") or []
        if results:
            return results[0]
        res = requests.post(
            base_url,
            json={"name": str(name), "time_period": str(time_period), "count": 0},
            headers=headers,
            timeout=10,
        )
        res.raise_for_status()
        return res.json()

    def _increase_sync(name: str) -> None:
        try:
            for time_period in usage_count.time_periods:
                obj = _get_or_create(name, time_period)
                object_id = str(obj.get("objectId") or "")
                if not object_id:
                    continue
                requests.put(
                    f"{base_url}/{object_id}",
                    json={"count": {"__op": "Increment", "amount": 1}},
                    headers=headers,
                    timeout=10,
                ).raise_for_status()
        except Exception as e:
            try:
                from log import logger

                logger.debug(f"report to lean cloud failed: {e}")
            except Exception:
                pass

    def _get_count(name: str, time_period: str) -> int:
        try:
            obj = _get_or_create(name, time_period)
            return int(obj.get("count", 0) or 0)
        except Exception:
            return 0

    usage_count.increase_counter_sync_lean_cloud = _increase_sync
    usage_count.get_count = _get_count


def install_log_and_stdout_bridge() -> None:
    _BridgeLogHandler().install()
    sys.stdout = _BridgeStdout(sys.stdout)  # type: ignore[assignment]
    sys.stderr = _BridgeStdout(sys.stderr)  # type: ignore[assignment]

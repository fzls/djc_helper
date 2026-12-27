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
    re.compile(r"(?i)(skey|p_skey|apps_p_skey|password|access_token|qc_k)\s*[:=]\s*[^&;,}\s\"']+"),
    re.compile(r"(?i)(cookies?\s*=\s*)\{[^}]*\}"),
]
_ANSI_PATTERN = re.compile(r"\x1b\[[0-9;]*m")


class MobileExit(Exception):
    """替代 PC 的 pause_and_exit / sys.exit，避免杀死内嵌 Python 运行时。"""


def sanitize(text: str) -> str:
    text = _ANSI_PATTERN.sub("", text)
    for pat in _SENSITIVE_PATTERNS:
        text = pat.sub(lambda m: m.group(0).split("=")[0].split(":")[0] + "=***", text)
    return text


def _emit_log(level: str, text: str) -> None:
    try:
        call("runtime.log", {"level": level, "text": sanitize(text)}, timeout=10)
    except Exception:
        pass


def _emit_print(text: str) -> None:
    try:
        call("runtime.print", {"text": sanitize(text)}, timeout=10)
    except Exception:
        pass


class _BridgeLogHandler:
    """轻量 logging.Handler，避免依赖 colorlog 之外的东西。"""

    def __init__(self) -> None:
        import logging

        self._handler = logging.Handler()
        self._handler.emit = self.emit  # type: ignore[method-assign]
        self._handler.setLevel(logging.INFO)

    def emit(self, record: Any) -> None:
        try:
            msg = record.getMessage()
            _emit_log(record.levelname, msg)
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
    def message_box(msg: str, title: str = "", *args, **kwargs) -> None:
        _emit_log("INFO", f"[{title}] {msg}")
        try:
            call("ui.alert", {"title": title, "text": sanitize(str(msg))}, timeout=600)
        except Exception:
            pass

    def async_message_box(msg: str, title: str = "", *args, **kwargs) -> None:
        message_box(msg, title)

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


def patch_usage_count(usage_count: Any) -> None:
    usage_count.increase_counter = lambda *a, **kw: None
    usage_count.get_count = lambda *a, **kw: 0
    usage_count.leancloud_api = lambda *a, **kw: None


def install_log_and_stdout_bridge() -> None:
    _BridgeLogHandler().install()
    sys.stdout = _BridgeStdout(sys.stdout)  # type: ignore[assignment]
    sys.stderr = _BridgeStdout(sys.stderr)  # type: ignore[assignment]

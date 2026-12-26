"""移动端 sys.modules stub 安装（必须在任何核心模块 import 之前执行）。

覆盖：
- psutil（util.py 顶层导入，桌面窗口/进程功能用）
- leancloud（usage_count.py 顶层导入并调用 leancloud.init）
- selenium.common.exceptions（util.py 顶层导入）
- pywin32 系列（util.py 函数内懒加载，兜底）
"""
from __future__ import annotations

import sys
import types


class _StubException(Exception):
    pass


def _make_module(name: str, **attrs) -> types.ModuleType:
    mod = types.ModuleType(name)
    mod.__file__ = "<mobile_stub>"
    for k, v in attrs.items():
        setattr(mod, k, v)
    sys.modules[name] = mod
    return mod


def install_module_stubs() -> None:
    # selenium.common.exceptions 三级模块层级（util.py:33, :106）
    selenium = _make_module("selenium")
    common = _make_module("selenium.common")
    exceptions = _make_module(
        "selenium.common.exceptions",
        WebDriverException=type("WebDriverException", (_StubException,), {}),
        TimeoutException=type("TimeoutException", (_StubException,), {}),
        NoSuchElementException=type("NoSuchElementException", (_StubException,), {}),
        InvalidArgumentException=type("InvalidArgumentException", (_StubException,), {}),
        NoSuchWindowException=type("NoSuchWindowException", (_StubException,), {}),
        StaleElementReferenceException=type("StaleElementReferenceException", (_StubException,), {}),
    )
    selenium.common = common
    common.exceptions = exceptions

    # psutil（util.py:31）
    psutil = _make_module(
        "psutil",
        NoSuchProcess=type("NoSuchProcess", (_StubException,), {}),
        AccessDenied=type("AccessDenied", (_StubException,), {}),
        process_iter=lambda *a, **kw: [],
        Process=lambda *a, **kw: None,
        cpu_count=lambda: 1,
    )

    # leancloud（usage_count.py:7, :19）
    leancloud = _make_module(
        "leancloud",
        init=lambda *a, **kw: None,
        Object=type("Object", (), {"extend": staticmethod(lambda name: object)}),
    )

    # pywin32 系列兜底（util.py 顶层依赖 win32con.MB_ICONINFORMATION）
    _make_module("win32con", MB_ICONINFORMATION=64, SW_MAXIMIZE=3, SW_MINIMIZE=6)
    for name in ("win32api", "win32gui", "win32process"):
        _make_module(name)

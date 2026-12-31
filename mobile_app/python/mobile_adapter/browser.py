"""移动端顶层浏览器抽象：只保留页面加载、主文档 JS 与 CookieManager 采集。"""

from __future__ import annotations

import time
from typing import Any, Protocol

from .bridge import call


class IMobileBrowser(Protocol):
    current_url: str

    def open(self, url: str, user_agent: str = "") -> None:
        pass

    def eval_js(self, script: str) -> Any:
        pass

    def get_cookies(self, url: str = "") -> list[dict]:
        pass

    def get_cookie(self, name: str, url: str = "") -> dict | None:
        pass

    def clear_cookies(self) -> None:
        pass

    def wait_for_cookie(self, name: str, timeout: float = 15.0, url: str = "") -> dict | None:
        pass

    def wait_for_url(self, keyword: str, timeout: float = 60.0) -> bool:
        pass

    def open_external_app(self, url: str) -> None:
        pass

    def on_resume(self) -> None:
        pass

    def quit(self) -> None:
        pass


class MobileBrowser:
    def __init__(self, user_agent: str = ""):
        self._user_agent = user_agent
        self._current_url = ""
        # 最近一次通过 open() 打开的 URL（授权页自动续跳兜底用）
        self.last_open_url = ""

    @property
    def current_url(self) -> str:
        return str(call("browser.currentUrl", {}, timeout=15) or self._current_url)

    def open(self, url: str, user_agent: str = "", visible: bool | None = None) -> None:
        ua = user_agent or self._user_agent
        self._current_url = url
        self.last_open_url = url
        params: dict[str, Any] = {"url": url, "userAgent": ua}
        if visible is not None:
            params["visible"] = visible
        call("browser.open", params, timeout=120)

    def hide(self) -> None:
        call("browser.hide", {}, timeout=15)

    def show(self) -> None:
        call("browser.show", {}, timeout=15)

    def eval_js(self, script: str) -> Any:
        return call("browser.eval", {"js": script}, timeout=60)

    def get_cookies(self, url: str = "") -> list[dict]:
        # url 为空时由 Dart 侧使用当前实际页面地址读取（登录后会跳转到 s_url 域名）
        raw = call("browser.cookies", {"url": url}, timeout=30) or []
        result: list[dict] = []
        for item in raw:
            result.append(
                {
                    "name": item.get("name", ""),
                    "value": item.get("value", ""),
                    "domain": item.get("domain", ""),
                    "path": item.get("path", "/"),
                }
            )
        return result

    def get_cookie(self, name: str, url: str = "") -> dict | None:
        for c in self.get_cookies(url):
            if c["name"] == name:
                return c
        return None

    def clear_cookies(self) -> None:
        call("browser.clear", {}, timeout=30)

    def wait_for_cookie(self, name: str, timeout: float = 15.0, url: str = "") -> dict | None:
        deadline = time.time() + timeout
        while time.time() < deadline:
            found = self.get_cookie(name, url)
            if found is not None and found.get("value"):
                return found
            time.sleep(0.5)
        return None

    def wait_for_url(self, keyword: str, timeout: float = 60.0) -> bool:
        deadline = time.time() + timeout
        while time.time() < deadline:
            if keyword in self.current_url:
                return True
            time.sleep(0.5)
        return False

    def wait_for_cookies(self, *names: str, timeout: float = 15.0) -> dict[str, str]:
        values: dict[str, str] = {}
        for name in names:
            cookie = self.wait_for_cookie(name, timeout=timeout)
            values[name] = cookie["value"] if cookie else ""
        return values

    def open_external_app(self, url: str) -> None:
        call("browser.openExternal", {"url": url}, timeout=60)

    def on_resume(self) -> None:
        call("browser.onResume", {}, timeout=30)

    def quit(self) -> None:
        try:
            call("browser.close", {}, timeout=15)
        except Exception:
            pass

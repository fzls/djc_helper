"""Python <-> Flutter 双向本地 IPC（HTTP JSON-RPC over 127.0.0.1）。

serious_python 官方推荐 Dart 与内嵌 Python 通过 REST/socket/文件通信，
而非直接调用 Python 函数；本模块在同一 App 进程的 loopback 上实现双向调用：

- Dart 侧先启动 HTTP server，把地址通过环境变量 DJC_BRIDGE_DART_URL 传给 Python；
- Python 侧启动自己的 HTTP server，并通过 runtime.ready 把端口回报给 Dart；
- Python -> Dart：call(method, params) 同步请求-响应；
- Dart -> Python：POST {"method": "runtime.start", "params": {...}} 到 Python server。
"""

from __future__ import annotations

import hmac
import json
import os
import threading
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from typing import Any, Callable

DEFAULT_CALL_TIMEOUT = 240


class BridgeError(RuntimeError):
    pass


class HostBridge:
    def __init__(self, dart_url: str | None = None):
        self.dart_url = dart_url or os.environ.get("DJC_BRIDGE_DART_URL", "")
        # 与 Flutter 宿主共享的随机鉴权令牌：两侧所有 loopback 请求都必须携带 X-DJC-Token
        self.token = os.environ.get("DJC_BRIDGE_TOKEN", "")
        self._server: ThreadingHTTPServer | None = None
        self._stop_event = threading.Event()
        self._handlers: dict[str, Callable[[dict], Any]] = {}

    def register(self, method: str, handler: Callable[[dict], Any]) -> None:
        self._handlers[method] = handler

    def _is_authorized(self, provided: str) -> bool:
        return bool(self.token) and hmac.compare_digest(provided or "", self.token)

    def call(self, method: str, params: dict | None = None, timeout: float = DEFAULT_CALL_TIMEOUT) -> Any:
        if not self.dart_url:
            raise BridgeError("DJC_BRIDGE_DART_URL 未设置，无法连接 Flutter 宿主")
        payload = json.dumps({"method": method, "params": params or {}}).encode("utf-8")
        req = urllib.request.Request(
            self.dart_url,
            data=payload,
            headers={"Content-Type": "application/json", "X-DJC-Token": self.token},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=timeout) as resp:
                data = json.loads(resp.read().decode("utf-8"))
        except OSError as e:
            raise BridgeError(f"调用 Flutter 宿主 {method} 失败: {e}") from e
        if not data.get("ok"):
            raise BridgeError(f"Flutter 宿主 {method} 返回错误: {data.get('error')}")
        return data.get("result")

    def _dispatch(self, method: str, params: dict) -> Any:
        handler = self._handlers.get(method)
        if handler is None:
            raise BridgeError(f"未知 Python 命令: {method}")
        return handler(params)

    def start_command_server(self) -> int:
        bridge = self

        class _Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt: str, *args) -> None:  # noqa: A002
                pass

            def _read_body(self) -> bytes:
                if "chunked" in (self.headers.get("Transfer-Encoding", "") or "").lower():
                    chunks: list[bytes] = []
                    while True:
                        size_line = self.rfile.readline().strip()
                        if not size_line:
                            break
                        size = int(size_line.split(b";")[0], 16)
                        if size == 0:
                            self.rfile.readline()
                            break
                        chunks.append(self.rfile.read(size))
                        self.rfile.readline()
                    return b"".join(chunks)
                length = int(self.headers.get("Content-Length", "0") or "0")
                return self.rfile.read(length) if length > 0 else b""

            def _send_json(self, status: int, payload: dict) -> None:
                body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_POST(self) -> None:  # noqa: N802
                if not bridge._is_authorized(self.headers.get("X-DJC-Token", "") or ""):
                    self._send_json(403, {"ok": False, "error": "unauthorized"})
                    return
                raw = self._read_body()
                try:
                    req = json.loads(raw.decode("utf-8") or "{}")
                    result = bridge._dispatch(req.get("method", ""), req.get("params") or {})
                    self._send_json(200, {"ok": True, "result": result})
                except Exception as e:  # noqa: BLE001
                    self._send_json(200, {"ok": False, "error": str(e)})

        self._server = ThreadingHTTPServer(("127.0.0.1", 0), _Handler)
        self._server.daemon_threads = True
        t = threading.Thread(target=self._server.serve_forever, daemon=True)
        t.start()
        return int(self._server.server_address[1])

    def notify_ready(self, port: int) -> None:
        self.call("runtime.ready", {"port": port})

    def wait_forever(self) -> None:
        try:
            self._stop_event.wait()
        except KeyboardInterrupt:
            pass
        finally:
            if self._server is not None:
                self._server.shutdown()
                self._server.server_close()


_BRIDGE: HostBridge | None = None


def get_bridge() -> HostBridge:
    global _BRIDGE
    if _BRIDGE is None:
        _BRIDGE = HostBridge()
    return _BRIDGE


def call(method: str, params: dict | None = None, timeout: float = DEFAULT_CALL_TIMEOUT) -> Any:
    return get_bridge().call(method, params, timeout)

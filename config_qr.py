"""PC 配置工具与移动端之间的配置二维码导入/导出（无 Qt 依赖）。

编码流程：把完整 Config 与默认配置做差异裁剪 → JSON → zlib → base64url，得到
``DJCCFG1:<payload>``。小配置可直接把该字符串放进单个二维码；较大配置由 PC 端
起一个带随机 token 的临时局域网 HTTP 服务，二维码仅包含 ``djcconfig://host:port/token``。
移动端解码后合并回默认完整配置，再走原有校验/补全/保存流程。
"""

from __future__ import annotations

import base64
import copy
import json
import secrets
import socket
import threading
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PREFIX = "DJCCFG1:"
# 直接写入单个二维码的最大字符数（控制二维码密度，便于手机相机识别）
DIRECT_QR_MAX_CHARS = 1600

_DYNAMIC_COMMON_KEYS = ("account_count", "netdisk_link_for_report")
_DYNAMIC_ACCOUNT_KEYS = ("sDjcSign", "sDeviceID", "aes_key", "rsa_public_key_file", "g_tk")

_OMIT = object()


def _to_raw(value) -> dict:
    from data_struct import to_raw_type

    return json.loads(json.dumps(to_raw_type(value)))


def config_to_transfer_raw(cfg) -> dict:
    """将 Config 对象转为可传输的完整 raw（去除动态生成字段）。"""
    raw = _to_raw(cfg)
    common = raw.get("common")
    if isinstance(common, dict):
        for key in _DYNAMIC_COMMON_KEYS:
            common.pop(key, None)
    for account in raw.get("account_configs") or []:
        if isinstance(account, dict):
            for key in _DYNAMIC_ACCOUNT_KEYS:
                account.pop(key, None)
    return raw


def _default_transfer_raw() -> dict:
    from config import AccountConfig, CommonConfig

    common = _to_raw(CommonConfig())
    for key in _DYNAMIC_COMMON_KEYS:
        common.pop(key, None)
    account = _to_raw(AccountConfig())
    for key in _DYNAMIC_ACCOUNT_KEYS:
        account.pop(key, None)
    return {"common": common, "account": account}


def _diff(default, current):
    if isinstance(default, dict) and isinstance(current, dict):
        out = {}
        for key, value in current.items():
            item = _diff(default.get(key), value)
            if item is not _OMIT:
                out[key] = item
        return out if out else _OMIT
    if isinstance(default, list) and isinstance(current, list):
        return _OMIT if current == default else copy.deepcopy(current)
    return _OMIT if current == default else copy.deepcopy(current)


def _deep_merge(existing, incoming):
    if isinstance(existing, dict) and isinstance(incoming, dict):
        result = copy.deepcopy(existing)
        for key, value in incoming.items():
            if key in result and isinstance(result[key], dict) and isinstance(value, dict):
                result[key] = _deep_merge(result[key], value)
            else:
                result[key] = copy.deepcopy(value)
        return result
    return copy.deepcopy(incoming)


def build_minimal_from_raw(full_raw: dict) -> dict:
    defaults = _default_transfer_raw()
    common_diff = _diff(defaults["common"], full_raw.get("common") or {})
    accounts = []
    for account in full_raw.get("account_configs") or []:
        account_diff = _diff(defaults["account"], account if isinstance(account, dict) else {})
        accounts.append({} if account_diff is _OMIT else account_diff)
    return {
        "v": 1,
        "common": {} if common_diff is _OMIT else common_diff,
        "account_configs": accounts,
    }


def encode_minimal(minimal: dict) -> str:
    text = json.dumps(minimal, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    compressed = zlib.compress(text, 9)
    encoded = base64.urlsafe_b64encode(compressed).decode("ascii").rstrip("=")
    return PREFIX + encoded


def encode_config(cfg) -> str:
    return encode_minimal(build_minimal_from_raw(config_to_transfer_raw(cfg)))


def decode_payload(payload: str) -> dict:
    text = (payload or "").strip()
    if not text.startswith(PREFIX):
        raise ValueError("不是有效的小助手配置二维码")
    encoded = text[len(PREFIX) :].strip()
    padding = "=" * ((4 - len(encoded) % 4) % 4)
    try:
        compressed = base64.urlsafe_b64decode(encoded + padding)
    except Exception as e:  # noqa: BLE001
        raise ValueError(f"二维码配置数据损坏: {e}") from e
    try:
        raw_bytes = zlib.decompress(compressed)
        minimal = json.loads(raw_bytes.decode("utf-8"))
    except Exception as e:  # noqa: BLE001
        raise ValueError(f"解析二维码配置失败: {e}") from e
    if not isinstance(minimal, dict):
        raise ValueError("二维码配置格式不正确")
    if minimal.get("v") != 1:
        raise ValueError(f"不支持的配置二维码版本: {minimal.get('v')}")
    return minimal


def merge_minimal_into_default(minimal: dict) -> dict:
    defaults = _default_transfer_raw()
    common = _deep_merge(defaults["common"], minimal.get("common") or {})
    accounts = []
    for account_diff in minimal.get("account_configs") or []:
        if not isinstance(account_diff, dict):
            raise ValueError("二维码配置中的账号数据格式不正确")
        accounts.append(_deep_merge(defaults["account"], account_diff))
    return {"common": common, "account_configs": accounts}


def get_lan_ip() -> str:
    try:
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.connect(("8.8.8.8", 80))
            ip = sock.getsockname()[0]
        finally:
            sock.close()
        if ip and not ip.startswith("127."):
            return ip
    except Exception:  # noqa: BLE001
        pass
    try:
        ip = socket.gethostbyname(socket.gethostname())
        if ip and not ip.startswith("127."):
            return ip
    except Exception:  # noqa: BLE001
        pass
    return "127.0.0.1"


class ConfigQrServer:
    """临时局域网 HTTP 服务：仅提供随机 token 对应的配置 payload，窗口关闭即停止。"""

    def __init__(self, payload: str):
        self.payload = payload.encode("utf-8")
        self.token = secrets.token_urlsafe(12)
        self.received = False
        self._server: ThreadingHTTPServer | None = None
        self._thread: threading.Thread | None = None

    def start(self) -> tuple[str, str]:
        payload_bytes = self.payload
        token = self.token
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, fmt, *args):  # noqa: A003
                pass

            def do_GET(self):  # noqa: N802
                if self.path.split("?")[0] != f"/{token}":
                    self.send_error(404)
                    return
                outer.received = True
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(payload_bytes)))
                self.end_headers()
                self.wfile.write(payload_bytes)

        self._server = ThreadingHTTPServer(("0.0.0.0", 0), Handler)
        self._server.daemon_threads = True
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()
        port = self._server.server_address[1]
        ip = get_lan_ip()
        url = f"djcconfig://{ip}:{port}/{token}"
        return url, f"{ip}:{port}"

    def stop(self) -> None:
        server = self._server
        self._server = None
        if server is not None:
            try:
                server.shutdown()
            except Exception:  # noqa: BLE001
                pass
            try:
                server.server_close()
            except Exception:  # noqa: BLE001
                pass

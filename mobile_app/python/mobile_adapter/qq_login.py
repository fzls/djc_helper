"""与 PC qq_login.py 输入/输出契约一致的移动端独立全自动登录实现。

不继承 PC 的 iframe 流程；通过顶层 WebView 加载 ptlogin / 目标域名，
再由原生 CookieManager 采集 Cookie 填入 LoginResult。
本模块顶层不 import 任何业务模块，避免 bootstrap 注入时机问题。
"""

from __future__ import annotations

import base64
import json
import os
import threading
import time
from urllib.parse import quote_plus

from data_struct import ConfigInterface

from .bridge import call
from .browser import MobileBrowser

# 多账号并发时共享同一块 WebView / CookieManager，登录流程必须全局串行
_LOGIN_LOCK = threading.RLock()

_STOP_CHECK = None


def set_stop_check(fn) -> None:
    """由 runtime 注入停止条件检查，便于停止按钮/通知中断等待中的登录流程。"""
    global _STOP_CHECK
    _STOP_CHECK = fn


def _raise_if_stopped() -> None:
    if _STOP_CHECK is None:
        return
    try:
        stopped = bool(_STOP_CHECK())
    except Exception:  # noqa: BLE001
        return
    if stopped:
        raise RuntimeError("已停止登录")


class LoginResult(ConfigInterface):
    def __init__(
        self,
        uin="",
        skey="",
        openid="",
        p_skey="",
        vuserid="",
        qc_openid="",
        qc_k="",
        apps_p_skey="",
        xinyue_openid="",
        xinyue_access_token="",
        qc_access_token="",
        qc_nickname="",
        iwan_openid="",
        iwan_access_token="",
        common_openid="",
        common_access_token="",
    ):
        self.uin = uin
        self.skey = skey
        self.p_skey = p_skey
        self.openid = openid
        self.vuserid = vuserid
        self.qc_openid = qc_openid
        self.qc_k = qc_k
        self.qc_access_token = qc_access_token
        self.qc_nickname = qc_nickname
        self.apps_p_skey = apps_p_skey
        self.xinyue_openid = xinyue_openid
        self.xinyue_access_token = xinyue_access_token
        self.iwan_openid = iwan_openid
        self.iwan_access_token = iwan_access_token
        self.common_openid = common_openid
        self.common_access_token = common_access_token
        self.guanjia_skey_version = 0


# 与 PC qq_login.py 一致的常量与描述
LOGIN_MODE_KEYS = [
    "normal",
    "xinyue",
    "qzone",
    "guanjia",
    "wegame",
    "club_vip",
    "iwan",
    "supercore",
    "djc",
    "jinggai",
]

# 手机端不支持的登录模式（wegame/guanjia）：开关禁用/跳过，不再尝试登录
UNSUPPORTED_LOGIN_MODES = {"wegame", "guanjia"}

# 与 PC qq_login.py 一致的 appid/daid/s_url 映射（来自 qq_login.py:_login）
LOGIN_URL_TABLE = {
    "normal": (21000127, 8, "https://dnf.qq.com/"),
    "qzone": (15000103, 5, "https://act.qzone.qq.com/"),
    "club_vip": (8000212, 18, "https://club.vip.qq.com/qqvip/acts2021/dnf"),
    "wegame": (1600001063, 733, "https://www.wegame.com.cn/"),
    "xinyue": (21000127, 8, "https://xinyue.qq.com/"),
    "guanjia": (716027609, 383, "https://guanjia.qq.com/"),
    "iwan": (21000127, 8, "https://iwan.qq.com/g/gift"),
    "supercore": (
        21000127,
        8,
        "https://act.supercore.qq.com/supercore/act/ac2cb66d798da4d71bd33c7a2ec1a7efb/index.html",
    ),
    "djc": (21000127, 8, "https://djc.qq.com/"),
    "jinggai": (21000127, 8, "https://dnf.qq.com/cp/a20260108covers2/index.html"),
}

# 各模式需访问的目标域名及 Cookie -> LoginResult 字段映射
MODE_COOKIE_TARGETS: dict[str, list[tuple[str, list[tuple[str, str]]]]] = {
    "normal": [
        ("https://apps.game.qq.com/", [("p_skey", "apps_p_skey")]),
    ],
    "qzone": [],
    "club_vip": [],
    "iwan": [
        (
            "https://iwan.qq.com/g/gift",
            [("vqq_openid", "iwan_openid"), ("vqq_access_token", "iwan_access_token")],
        ),
    ],
    "supercore": [
        ("https://act.supercore.qq.com/", [("openid", "common_openid"), ("access_token", "common_access_token")]),
    ],
    "jinggai": [],
}

# QQ Connect OAuth 登录模式（appid + redirect_uri + authorize url）
DJC_OAUTH_APPID = "1101958653"
DJC_OAUTH_REDIRECT_URI = "https://daoju.qq.com/connect/qc_redirect.html"
DJC_OAUTH_URL = (
    "https://graph.qq.com/oauth2.0/authorize?response_type=code"
    f"&client_id={DJC_OAUTH_APPID}"
    f"&redirect_uri={quote_plus(DJC_OAUTH_REDIRECT_URI)}"
    "&scope=get_user_info&state=STATE"
)

# 心悦真实 QQ Connect OAuth 参数（来自一步助手 QQHelper.LinkAuth_Xinyue / Oauth2_0Authorize_Xinyue）
XINYUE_OAUTH_APPID = "101478665"
XINYUE_OAUTH_REDIRECT_URI = "http://xinyue.qq.com/comm-htdocs/login/qc_redirect.html"
XINYUE_OAUTH_URL = (
    "https://graph.qq.com/oauth2.0/authorize?response_type=code"
    f"&client_id={XINYUE_OAUTH_APPID}"
    f"&redirect_uri={quote_plus(XINYUE_OAUTH_REDIRECT_URI)}"
    "&scope=get_user_info&state=STATE"
)

# 井盖杯挑战赛页面使用 QQ Connect OAuth（appid=101491592，来自活动页 milo 登录 SDK 实际拼装的嵌套回调）
JINGGAI_OAUTH_APPID = "101491592"
_JINGGAI_S_URL_B64 = base64.b64encode(LOGIN_URL_TABLE["jinggai"][2].encode("utf-8")).decode("ascii")
_JINGGAI_INNER_REDIRECT_URI = (
    f"https://milo.qq.com/comm-htdocs/login/qc_redirect.html?appid={JINGGAI_OAUTH_APPID}" f"&s_url={_JINGGAI_S_URL_B64}"
)
JINGGAI_OAUTH_REDIRECT_URI = (
    _JINGGAI_INNER_REDIRECT_URI
    + f"&parent_domain={quote_plus('https://dnf.qq.com')}"
    + f"&redirect_uri={quote_plus(_JINGGAI_INNER_REDIRECT_URI)}"
)
JINGGAI_OAUTH_URL = (
    "https://graph.qq.com/oauth2.0/authorize?response_type=code"
    f"&client_id={JINGGAI_OAUTH_APPID}"
    f"&redirect_uri={quote_plus(JINGGAI_OAUTH_REDIRECT_URI)}"
    "&scope=get_user_info&state=STATE"
)

# 爱玩页面登录使用 QQ Connect OAuth（来自 login-qt.htm 点击「QQ登录」的实际跳转）
IWAN_OAUTH_APPID = "101489622"
IWAN_OAUTH_REDIRECT_URI = "https://iwan.qq.com/login/qqcallback?ru=" + quote_plus("https://iwan.qq.com/g/gift")
IWAN_OAUTH_URL = (
    "https://graph.qq.com/oauth2.0/authorize?response_type=code"
    f"&client_id={IWAN_OAUTH_APPID}"
    f"&redirect_uri={quote_plus(IWAN_OAUTH_REDIRECT_URI)}"
    "&state=123"
)

# 超享玩活动页登录使用 QQ Connect OAuth（appid=101813972，来自活动页 #ptLoginBtn 跳转的 graph authorize 参数）
SUPERCORE_OAUTH_APPID = "101813972"
_SUPERCORE_S_URL_B64 = (
    base64.urlsafe_b64encode(LOGIN_URL_TABLE["supercore"][2].encode("utf-8")).decode("ascii").rstrip("=")
)
_SUPERCORE_INNER_REDIRECT_URI = (
    f"https://supercore.qq.com/comm-htdocs/login/qc_redirect.html"
    f"?appid={SUPERCORE_OAUTH_APPID}&s_url={_SUPERCORE_S_URL_B64}"
)
SUPERCORE_OAUTH_REDIRECT_URI = (
    f"https://supercore.qq.com/comm-htdocs/login/qc_redirect.html"
    f"?appid={SUPERCORE_OAUTH_APPID}&s_url={_SUPERCORE_S_URL_B64}"
    f"&parent_domain={quote_plus('https://act.supercore.qq.com')}"
    f"&redirect_uri={quote_plus(_SUPERCORE_INNER_REDIRECT_URI)}"
)
SUPERCORE_OAUTH_URL = (
    "https://graph.qq.com/oauth2.0/authorize?response_type=code"
    f"&client_id={SUPERCORE_OAUTH_APPID}"
    f"&redirect_uri={quote_plus(SUPERCORE_OAUTH_REDIRECT_URI)}"
    "&scope=get_user_info&state=STATE"
)

OAUTH_LOGIN_CONFIGS = {
    "djc": {"appid": DJC_OAUTH_APPID, "redirect_uri": DJC_OAUTH_REDIRECT_URI, "authorize_url": DJC_OAUTH_URL},
    "xinyue": {
        "appid": XINYUE_OAUTH_APPID,
        "redirect_uri": XINYUE_OAUTH_REDIRECT_URI,
        "authorize_url": XINYUE_OAUTH_URL,
    },
    "jinggai": {
        "appid": JINGGAI_OAUTH_APPID,
        "redirect_uri": JINGGAI_OAUTH_REDIRECT_URI,
        "authorize_url": JINGGAI_OAUTH_URL,
    },
    "iwan": {
        "appid": IWAN_OAUTH_APPID,
        "redirect_uri": IWAN_OAUTH_REDIRECT_URI,
        "authorize_url": IWAN_OAUTH_URL,
    },
    "supercore": {
        "appid": SUPERCORE_OAUTH_APPID,
        "redirect_uri": SUPERCORE_OAUTH_REDIRECT_URI,
        "authorize_url": SUPERCORE_OAUTH_URL,
    },
}

ONE_KEY_CALLBACK_SCHEME = "djcmobile://"


def get_login_url_for_mode(login_mode: str, style: int = 39) -> str:
    appid, daid, s_url = LOGIN_URL_TABLE.get(login_mode, LOGIN_URL_TABLE["normal"])
    return (
        f"https://xui.ptlogin2.qq.com/cgi-bin/xlogin?appid={appid}&daid={daid}"
        f"&s_url={quote_plus(s_url)}&style={style}&theme=2&target=self"
    )


class QQLogin:
    login_type_auto_login = "账密自动登录"
    login_type_qr_login = "扫码登录"
    login_mode_normal = "normal"
    login_mode_xinyue = "xinyue"
    login_mode_qzone = "qzone"
    login_mode_guanjia = "guanjia"
    login_mode_wegame = "wegame"
    login_mode_club_vip = "club_vip"
    login_mode_iwan = "iwan"
    login_mode_supercore = "supercore"
    login_mode_djc = "djc"
    login_mode_jinggai = "jinggai"
    login_mode_to_description = {
        login_mode_normal: "普通",
        login_mode_xinyue: "心悦",
        login_mode_qzone: "QQ空间",
        login_mode_guanjia: "电脑管家",
        login_mode_wegame: "Wegame",
        login_mode_club_vip: "club.vip",
        login_mode_iwan: "爱玩",
        login_mode_supercore: "超享玩",
        login_mode_djc: "道聚城",
        login_mode_jinggai: "井盖",
    }

    def __init__(self, common_config, window_index=1):
        self.cfg = common_config
        self.window_index = window_index
        self.name = ""
        self.account = ""
        self.password = ""
        self.browser: MobileBrowser | None = None
        # 调试覆盖用：非 None 时优先于本机 ui_settings.json 的 mobile_one_key_login_enabled
        self.one_key_override: bool | None = None

    def check_and_download_chrome_ahead(self):
        """兼容 main_def.py:248，手机端无需 Chrome。"""
        return None

    def _log(self, text: str) -> None:
        try:
            call("runtime.log", {"level": "INFO", "text": text}, timeout=10)
        except Exception:
            pass

    def _page_info(self, browser: MobileBrowser) -> str:
        try:
            return str(
                browser.eval_js(
                    "JSON.stringify({t:document.title,u:location.href,"
                    "pwd:(function(){var e=document.querySelector('#pwdlogin');return !!e && !!(e.offsetWidth||e.offsetHeight);})(),"
                    "u_in:!!document.querySelector('#u'),p_in:!!document.querySelector('#p'),"
                    "go:!!document.querySelector('#go'),"
                    "cap:(function(){var s=['#cap_iframe','#new_vcode','#tcaptcha_iframe','iframe[src*=\"captcha\"]','.tcaptcha-transform','#tcaptcha_transform_dy'];"
                    "for(var i=0;i<s.length;i++){var e=document.querySelector(s[i]);if(e&&(e.offsetWidth||e.offsetHeight))return true;}return false;})(),"
                    "ver:(function(){var fs=document.querySelectorAll('iframe');for(var i=0;i<fs.length;i++){var f=fs[i];"
                    "if((f.offsetWidth||f.offsetHeight)&&/verify|sms/i.test(f.src||''))return true;}return false;})(),"
                    "txt:(((document.body&&document.body.innerText)||'').replace(/\\s+/g,' ')).slice(0,100),"
                    "err:((document.querySelector('#error_message')||{}).innerText||'').slice(0,80)})"
                )
            )
        except Exception as e:  # noqa: BLE001
            return f"<页面状态读取失败: {e}>"

    def _should_try_one_key(self) -> bool:
        """读取本机 ui_settings.json 中独立的一键登录开关（mobile_one_key_login_enabled，默认 True），不复用 PC 开关。"""
        if self.one_key_override is not None:
            return self.one_key_override
        data_dir = os.path.abspath(os.environ.get("DJC_MOBILE_DATA_DIR") or os.getcwd())
        candidates = [
            os.path.join(os.path.dirname(data_dir), "ui_settings.json"),
            os.path.join(data_dir, "ui_settings.json"),
        ]
        for path in candidates:
            try:
                if os.path.isfile(path):
                    with open(path, encoding="utf-8") as f:
                        raw = json.load(f)
                    if isinstance(raw, dict):
                        return raw.get("mobile_one_key_login_enabled", True) is not False
            except Exception:  # noqa: BLE001
                continue
        return True

    def _emit_login_context(
        self, active: bool, login_mode: str = "", auto: bool = True, mode_desc: str = "", notify: bool = True
    ) -> None:
        try:
            scene_map = {
                "normal": "普通票据",
                "qzone": "QQ空间票据",
                "xinyue": "心悦票据",
                "djc": "道聚城票据",
                "club_vip": "club.vip票据",
                "iwan": "爱玩票据",
                "supercore": "超享玩票据",
                "jinggai": "井盖杯票据",
            }
            scene = scene_map.get(login_mode, login_mode or "登录")
            acc = self.name or (f"{self.account[:3]}***" if self.account else "当前账号")
            payload = {"active": active, "notify": notify}
            if active:
                payload.update(
                    {"account": acc, "scene": scene, "modeDesc": mode_desc or ("账密自动登录" if auto else "一键登录")}
                )
            call("ui.loginContext", payload, timeout=5)
        except Exception:  # noqa: BLE001
            pass

    def _enable_consent_auto_click(self, seconds: int = 45) -> bool:
        """打开 QQ 授权页「同意」自动点击的时间窗口（需已开启无障碍服务，对齐 PC 自动授权体验）。"""
        try:
            call("ui.enableConsentAutoClick", {"seconds": seconds}, timeout=5)
            return True
        except Exception:  # noqa: BLE001
            return False

    def _try_mobile_one_key(self, browser: MobileBrowser, login_mode: str) -> LoginResult:
        """拉起手机 QQ 一键授权并等待回跳拿到 skey；超时/账号不符返回空 LoginResult 供调用方回退。"""
        lr = LoginResult()
        one_key_status = "disabled"
        if self._enable_consent_auto_click(45):
            self._log("已开启授权页自动点击（约45秒内自动点「同意」，无需手动操作）")
        else:
            self._log("提示：可在【其他功能 → 权限】开启「QQ 授权页自动点击」后全自动同意（当前需手动点一次「同意」）")
        for attempt in range(1, 4):
            one_key_status = self._try_one_key(browser)
            self._log(f"一键登录尝试第{attempt}次: {one_key_status}")
            if one_key_status == "onekey_started" or one_key_status.startswith("error:"):
                break
            time.sleep(1.5)
            # 重试前顺带刷新窗口，保证 QQ 页出现时窗口仍有效
            self._enable_consent_auto_click(45)
        if one_key_status != "onekey_started":
            self._log(f"一键授权未能拉起手机 QQ（{one_key_status}）")
            return lr

        self._hint("请在手机 QQ 中确认授权登录（完成后自动回到本 App；若跳到浏览器请返回本应用，30 秒未完成将回退）")
        self._emit_login_context(True, login_mode, auto=False, mode_desc="等待QQ授权", notify=False)
        one_key_deadline = time.time() + self.ONE_KEY_WAIT_SECONDS
        stuck_since = 0.0
        reloaded = False
        try:
            while time.time() < one_key_deadline:
                _raise_if_stopped()
                ck = self._read_cookie_map(browser, url="https://qq.com/")
                if ck.get("skey") and ck.get("uin"):
                    lr.uin = ck.get("uin", "")
                    lr.skey = ck["skey"]
                    break
                # 兜底：免确认/手动同意后 jump→check_sig 已建立 QQ 登录态，但 WebView 可能停在
                # QQ 互联官网首页（connect.qq.com/，用户看到的是官网营销页），OAuth authorize
                # 不会自动继续 → 重新打开授权登录页，QQ 登录态会自动续跳完成授权
                cur = ""
                try:
                    cur = str(browser.current_url or "")
                except Exception:  # noqa: BLE001
                    cur = ""
                if self._stuck_on_connect_home(cur):
                    stuck_since = stuck_since or time.time()
                    if not reloaded and time.time() - stuck_since >= 3.0:
                        reloaded = True
                        target = getattr(browser, "last_open_url", "") or ""
                        if target:
                            self._log("检测到停在 QQ 互联首页，自动返回授权登录页继续…")
                            browser.open(target)
                else:
                    stuck_since = 0.0
                time.sleep(1.0)
        except Exception:
            # 停止/异常时 QQ 授权页可能还留在前台，先切回本 App 再交给上层处理
            self._bring_app_to_front()
            raise
        if lr.skey and self.account and self.account.isdigit() and self.account not in ("123456789",):
            actual_qq = str(lr.uin)[1:].lstrip("0") if str(lr.uin).startswith("o") else str(lr.uin)
            if actual_qq and actual_qq != self.account:
                self._log(f"一键登录得到的QQ({actual_qq})与配置QQ({self.account})不一致，放弃本次一键结果")
                return LoginResult()
        if lr.skey:
            self._log(f"一键授权成功拿到票据（uin 尾号 {lr.uin[-4:]}）")
            # 心悦等 OAuth 场景：skey 已建立但 WebView 可能仍停在 QQ 互联官网首页，
            # authorize 不会自动继续（qc code 拿不到，上层会一直轮询）→ 顺手续跳一次
            try:
                cur = str(browser.current_url or "")
                if self._stuck_on_connect_home(cur):
                    target = getattr(browser, "last_open_url", "") or ""
                    if target:
                        self._log("登录态已就绪，自动返回授权页完成 OAuth 授权…")
                        browser.open(target)
            except Exception:  # noqa: BLE001
                pass
        else:
            self._log("一键授权等待超时未拿到票据")
            # 超时后手机 QQ 的授权页（QuickLoginAuthorityActivity）仍在最前台，
            # 若此时回退账密登录，用户会一直看到「同意」页以为卡死；主动把本 App 任务切回前台。
            self._bring_app_to_front()
        return lr

    @staticmethod
    def _stuck_on_connect_home(url: str) -> bool:
        """WebView 是否停在 QQ 互联官网首页（根路径，非 OAuth authorize/回调页）。"""
        if not url.startswith(("https://connect.qq.com", "http://connect.qq.com")):
            return False
        from urllib.parse import urlparse

        return urlparse(url).path in ("", "/")

    def _bring_app_to_front(self) -> None:
        """把本 App 任务切回前台（用于一键授权超时/失败后收起仍停留在前台的手机 QQ 授权页）。"""
        try:
            call("ui.bringToFront", {}, timeout=5)
        except Exception:  # noqa: BLE001
            pass

    def _try_one_key(self, browser: MobileBrowser) -> str:
        """通过 wtloginmqq 拉起手机 QQ 一键授权；QQ 回调 djcmobile:// 后由 Flutter 载入 https 回调页完成登录。"""
        import hashlib
        from urllib.parse import quote

        info_js = """
        (function() {
          try {
            var pt = window.pt || {};
            var sUrl = pt.s_url || "";
            if (!sUrl) {
              var m = /[?&]s_url=([^&]+)/.exec(location.href);
              if (m) { try { sUrl = decodeURIComponent(m[1]); } catch (e) {} }
            }
            return JSON.stringify({
              loginUrl: pt.loginUrl || "",
              s_url: sUrl,
              appid: window.ptui_appid || "",
              daid: window.ptui_daid || "",
              style: window.ptui_style || "",
              thirdAid: window.ptui_pt_3rd_aid || "",
              ua: navigator.userAgent || ""
            });
          } catch (e) { return "error:" + e; }
        })()
        """
        try:
            raw = str(browser.eval_js(info_js) or "")
        except Exception as e:  # noqa: BLE001
            return f"error:{e}"
        if not raw.startswith("{"):
            return "unavailable:" + raw[:80]
        try:
            info = json.loads(raw)
        except Exception:  # noqa: BLE001
            return "unavailable:bad_json"

        login_url = str(info.get("loginUrl") or "")
        if not login_url:
            try:
                current_url = str(browser.current_url or "")
            except Exception:
                current_url = ""
            if "ptlogin2.qq.com" in current_url:
                login_url = "https://ssl.ptlogin2.qq.com/"
        if not login_url:
            return "unavailable:not_ptlogin_page"
        if not login_url.endswith("/"):
            login_url += "/"

        s_url = str(info.get("s_url") or "")
        if not s_url:
            return "unavailable:no_s_url"
        appid = str(info.get("appid") or "")
        daid = str(info.get("daid") or "")
        style = str(info.get("style") or self.LOGIN_STYLE)
        third_aid = str(info.get("thirdAid") or "")
        ua = str(info.get("ua") or "").lower()
        pt_ua = hashlib.md5(ua.encode("utf-8")).hexdigest().upper()

        p_url = f"{login_url}jump?u1={quote(s_url, safe='')}&pt_report=1"
        if appid:
            p_url += f"&pt_aid={appid}"
        if daid:
            p_url += f"&daid={daid}"
        p_url += f"&style={style}&pt_ua={pt_ua}&pt_browser=Chrome"
        if third_aid and third_aid != "0":
            p_url += f"&pt_3rd_aid={third_aid}"

        # schemacallback 使用明文 scheme（与一步助手 astep:// 一致，避免过度编码后 QQ 不识别）
        wtlogin_url = (
            "wtloginmqq://ptlogin/qlogin?p=" + quote(p_url, safe="") + "&schemacallback=" + ONE_KEY_CALLBACK_SCHEME
        )
        self._log(f"一键登录拉起手机 QQ: {wtlogin_url}")
        try:
            browser.open_external_app(wtlogin_url)
        except Exception as e:  # noqa: BLE001
            return f"error:{e}"
        return "onekey_started"

    def _try_fill_credentials(self, browser: MobileBrowser) -> str:
        """移动风格 ptlogin（style=35）账密自动填表：密码面板 #u/#p + div#go。"""
        if not self.account or not self.password:
            return "skip"
        ua = json.dumps(self.account)
        pwd = json.dumps(self.password)
        script = f"""
        (function() {{
          function vis(el) {{ return !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length)); }}
          var pwdPanel = document.querySelector('#pwdlogin');
          if (!vis(pwdPanel)) {{
            var sw = document.querySelector('#qrlogin_switch') || document.querySelector('#switcher_plogin');
            if (sw) {{ sw.click(); return 'switched'; }}
          }}
          var u = document.querySelector('#u') || document.querySelector('input[name="u"]');
          var p = document.querySelector('#p') || document.querySelector('input[name="p"]');
          var btn = document.querySelector('#go') || document.querySelector('#login_button') || document.querySelector('#login');
          if (!u || !p || !btn) return 'missing';
          function setVal(el, v) {{
            el.focus();
            el.value = v;
            el.dispatchEvent(new Event('input', {{bubbles: true}}));
            el.dispatchEvent(new Event('change', {{bubbles: true}}));
          }}
          setVal(u, {ua});
          setVal(p, {pwd});
          // 移动端 ptlogin 把提交逻辑挂在 touchstart（pt.submitEvent）上，普通 .click() 不会触发
          if (window.pt && typeof window.pt.submitEvent === 'function') {{
            window.pt.submitEvent();
            return 'filled:submitEvent';
          }}
          var r = btn.getBoundingClientRect(), x = r.left + r.width / 2, y = r.top + r.height / 2;
          try {{
            var t = new Touch({{identifier: Date.now() % 100000, target: btn, clientX: x, clientY: y,
              pageX: x + window.scrollX, pageY: y + window.scrollY, screenX: x, screenY: y, radiusX: 10, radiusY: 10, force: 1}});
            btn.dispatchEvent(new TouchEvent('touchstart', {{bubbles: true, cancelable: true, touches: [t], targetTouches: [t], changedTouches: [t]}}));
          }} catch (e) {{}}
          btn.click();
          return 'filled:fallback';
        }})()
        """
        try:
            return str(browser.eval_js(script))
        except Exception as e:  # noqa: BLE001
            return f"error:{e}"

    LOGIN_STYLE = 35  # 移动端风格：二维码/快捷/密码同页（需手机 + 手机QQ）
    LOGIN_WAIT_SECONDS = 300
    ONE_KEY_WAIT_SECONDS = 30
    # 一键登录（wtloginmqq:// + schemacallback=djcmobile://）：QQ 授权后由 MainActivity 回调 Flutter 载入 https 回调页；
    # 失败或未安装手机 QQ 时自动回退账密登录。
    # 默认关闭：实测部分手机 QQ 版本会忽略 schemacallback，改用默认浏览器打开 https://ssl.ptlogin2.qq.com/jump，
    # 导致无法自动回传登录态（仍可通过配置/调试参数 one_key=True 单独开启尝试）。
    TRY_ONE_KEY = True

    def _hint(self, text: str) -> None:
        """在登录页顶部展示/清除醒目提示（验证码、短信验证等需要用户操作时）。"""
        try:
            if text:
                call("browser.show", {}, timeout=10)
            call("ui.hint", {"text": text}, timeout=10)
        except Exception:
            pass

    def _click_authorize(self, browser: MobileBrowser) -> str:
        """在 QQ Connect 授权确认页点击「授权并登录/同意」按钮。"""
        script = """
        (function() {
          function vis(el) { return !!(el && (el.offsetWidth || el.offsetHeight || el.getClientRects().length)); }
          var cands = Array.prototype.slice.call(document.querySelectorAll('a,button,input[type=button],input[type=submit],div[role=button],.btn,.bt,.button'));
          for (var i = 0; i < cands.length; i++) {
            var e = cands[i];
            if (!vis(e)) continue;
            var t = ((e.innerText || e.value || '') + '').trim();
            if (/授权并登录|授权登录|授权|同意|允许|确定登录/.test(t)) {
              try {
                e.focus();
                e.click();
                var r = e.getBoundingClientRect();
                var touch = new Touch({identifier: Date.now() % 100000, target: e, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2,
                  pageX: r.left + r.width / 2 + window.scrollX, pageY: r.top + r.height / 2 + window.scrollY, screenX: r.left + r.width / 2, screenY: r.top + r.height / 2, radiusX: 10, radiusY: 10, force: 1});
                e.dispatchEvent(new TouchEvent('touchstart', {bubbles: true, cancelable: true, touches: [touch], targetTouches: [touch], changedTouches: [touch]}));
                e.dispatchEvent(new TouchEvent('touchend', {bubbles: true, cancelable: true, touches: [], targetTouches: [], changedTouches: [touch]}));
              } catch (err) {}
              return 'clicked:' + t.slice(0, 24);
            }
          }
          return 'no_btn:' + ((document.body && document.body.innerText) || '').replace(/\\s+/g, ' ').slice(0, 80);
        })()
        """
        try:
            return str(browser.eval_js(script))
        except Exception as e:  # noqa: BLE001
            return f"error:{e}"

    def _finish_djc_oauth(self, browser: MobileBrowser, lr: LoginResult) -> LoginResult:
        """QQ 登录完成后继续完成 QQ Connect 授权，拿 code 换 openid/access_token。"""
        import re
        import time as _t
        from urllib.parse import parse_qs, urlparse

        import requests

        deadline = _t.time() + 90
        last_action = 0.0
        url = ""
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if "code=" in url and ("qc_redirect" in url or "milo.qq.com" in url):
                break
            # 已经到达非登录页（授权确认页/跳转页）时，尝试点击授权按钮
            if "xui.ptlogin2" not in url and "ptlogin2.qq.com" not in url and _t.time() - last_action >= 3:
                res = self._click_authorize(browser)
                self._log(f"授权确认页处理: {res} | url={url[:120]} | {self._page_info(browser)}")
                last_action = _t.time()
            _t.sleep(1.0)

        qs = parse_qs(urlparse(url).query)
        code = (qs.get("code") or [""])[0]
        if not code:
            self._log(f"道聚城 OAuth 未拿到 code，当前 url={url[:160]}")
            return lr
        self._log("道聚城 OAuth 已拿到 code，开始换取 openid/access_token")
        data: dict = {}
        # 方式一：在 WebView 的 qc_redirect 页面内以 JSONP 调用（与道聚城前端行为一致，避免 Referer/编码差异）
        try:
            js = (
                "(function(){var code=%s;window.__djcEx=null;window.djcQcCb=function(o){window.__djcEx=o;};"
                "var s=document.createElement('script');"
                "s.src='https://ams.game.qq.com/ams/userLoginSvr?a=qcCodeToOpenId&qc_code='+encodeURIComponent(code)"
                "+'&appid=%s&redirect_uri='+encodeURIComponent(%s)+'&callback=djcQcCb&_='+Date.now();"
                "document.body.appendChild(s);return 'jsonp_started';})()"
                % (json.dumps(code), DJC_OAUTH_APPID, json.dumps(DJC_OAUTH_REDIRECT_URI))
            )
            self._log(f"道聚城 JSONP 发起: {browser.eval_js(js)}")
            deadline2 = _t.time() + 12
            while _t.time() < deadline2:
                _raise_if_stopped()
                res = browser.eval_js("window.__djcEx ? JSON.stringify(window.__djcEx) : ''")
                if res:
                    data = json.loads(str(res))
                    break
                _t.sleep(0.5)
            if not data:
                self._log("道聚城 JSONP 换取超时，改用 requests 兜底")
        except Exception as e:  # noqa: BLE001
            self._log(f"道聚城 JSONP 换取异常: {e}")

        if not data:
            # 方式二：requests 兜底（仅传前端实际使用的四个参数）
            try:
                r = requests.get(
                    "https://ams.game.qq.com/ams/userLoginSvr",
                    params={
                        "a": "qcCodeToOpenId",
                        "qc_code": code,
                        "appid": DJC_OAUTH_APPID,
                        "redirect_uri": DJC_OAUTH_REDIRECT_URI,
                    },
                    timeout=15,
                )
                m = re.search(r"\{.*\}", r.text or "", re.S)
                if m:
                    data = json.loads(m.group(0))
            except Exception as e:  # noqa: BLE001
                self._log(f"道聚城 requests 换取异常: {e}")

        try:
            self._log(
                f"道聚城 code 换取结果: iRet={data.get('iRet')} keys={list(data.keys())} msg={str(data.get('sMsg') or data.get('msg') or '')[:80]}"
            )
            openid = str(data.get("openid") or data.get("openId") or "")
            token = str(data.get("access_token") or data.get("accessToken") or "")
            if not openid:
                inner = data.get("data") if isinstance(data.get("data"), dict) else {}
                openid = str(inner.get("openid") or inner.get("openId") or "")
                token = token or str(inner.get("access_token") or inner.get("accessToken") or "")
            if openid and token:
                lr.common_openid = openid
                lr.common_access_token = token
                self._log(f"道聚城 OAuth 成功: openid_len={len(openid)} token_len={len(token)}")
                # 道聚城页面在 qcCodeToOpenId 之后还会调用 LoginReturnInfo 校验接口，把登录态换成手Q互联态
                try:
                    js2 = (
                        "(function(){window.__djcChk=null;window.djcChkCb=function(o){window.__djcChk=o;};"
                        "var s=document.createElement('script');"
                        "s.src='https://ams.game.qq.com/ams/userLoginSvr?callback=djcChkCb&acctype=qc&appid=%s"
                        "&openid='+encodeURIComponent(%s)+'&access_token='+encodeURIComponent(%s)+'&game=dnf&_='+Date.now();"
                        "document.body.appendChild(s);return 'chk_started';})()"
                        % (DJC_OAUTH_APPID, json.dumps(openid), json.dumps(token))
                    )
                    browser.eval_js(js2)
                    chk: dict = {}
                    d3 = _t.time() + 10
                    while _t.time() < d3:
                        _raise_if_stopped()
                        res2 = browser.eval_js("window.__djcChk ? JSON.stringify(window.__djcChk) : ''")
                        if res2:
                            chk = json.loads(str(res2))
                            break
                        _t.sleep(0.4)
                    chk_openid = str(chk.get("openid") or "")
                    chk_token = str(chk.get("access_token") or "")
                    self._log(
                        f"道聚城 LoginReturnInfo 响应: errCode={chk.get('errorCode')} "
                        f"openid_len={len(chk_openid)} token_len={len(chk_token)} "
                        f"same_openid={chk_openid == openid} same_token={chk_token == token}"
                    )
                    if chk.get("errorCode") == 0 and chk_openid and chk_token:
                        # LoginReturnInfo 返回的是手Q互联态 token，道聚城接口需要这一组
                        lr.common_openid = chk_openid
                        lr.common_access_token = chk_token
                    # 校验接口也可能通过 Set-Cookie 更新 .qq.com 域下的 openid/access_token（手Q互联态）
                    cookies = {c["name"]: c["value"] for c in browser.get_cookies("https://daoju.qq.com/")}
                    new_openid = cookies.get("openid", "")
                    new_token = cookies.get("access_token", "")
                    if new_openid and new_openid != openid:
                        self._log(f"道聚城 Cookie 中的 openid 已更新: len={len(new_openid)}")
                        lr.common_openid = new_openid
                    if new_token and new_token != token:
                        self._log(f"道聚城 Cookie 中的 access_token 已更新: len={len(new_token)}")
                        lr.common_access_token = new_token
                except Exception as e2:  # noqa: BLE001
                    self._log(f"道聚城 LoginReturnInfo 校验异常: {e2}")
            else:
                self._log(f"道聚城 code 换取未包含 openid/token: {str(data)[:160]}")
        except Exception as e:  # noqa: BLE001
            self._log(f"道聚城 code 换取结果解析异常: {e}")
        return lr

    def _finish_xinyue_oauth(self, browser: MobileBrowser, lr: LoginResult) -> LoginResult:
        """心悦 QQ Connect OAuth 收尾：等 qc_redirect 回调拿 code，再换 openid/access_token（appid=101478665）。"""
        import re
        import time as _t
        from urllib.parse import parse_qs, urlparse

        import requests

        deadline = _t.time() + 90
        last_action = 0.0
        url = ""
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if "code=" in url and "qc_redirect" in url:
                break
            if "xui.ptlogin2" not in url and "ptlogin2.qq.com" not in url and _t.time() - last_action >= 3:
                res = self._click_authorize(browser)
                self._log(f"心悦授权确认页处理: {res} | url={url[:120]}")
                last_action = _t.time()
            _t.sleep(1.0)

        qs = parse_qs(urlparse(url).query)
        code = (qs.get("code") or [""])[0]
        if not code:
            self._log(f"心悦 OAuth 未拿到 code，当前 url={url[:160]}")
            return lr
        self._log("心悦 OAuth 已拿到 code，开始换取 openid/access_token")
        data: dict = {}
        # 方式一：在 WebView 回调页内以 JSONP 调用（与一步助手 LinkAuth_Xinyue 一致）
        try:
            js = (
                "(function(){var code=%s;window.__xyEx=null;window.xyQcCb=function(o){window.__xyEx=o;};"
                "var s=document.createElement('script');"
                "s.src='https://ams.game.qq.com/ams/userLoginSvr?a=qcCodeToOpenId&qc_code='+encodeURIComponent(code)"
                "+'&appid=%s&redirect_uri='+encodeURIComponent(%s)+'&callback=xyQcCb&_='+Date.now();"
                "document.body.appendChild(s);return 'jsonp_started';})()"
                % (json.dumps(code), XINYUE_OAUTH_APPID, json.dumps(XINYUE_OAUTH_REDIRECT_URI))
            )
            self._log(f"心悦 JSONP 发起: {browser.eval_js(js)}")
            deadline2 = _t.time() + 12
            while _t.time() < deadline2:
                _raise_if_stopped()
                res = browser.eval_js("window.__xyEx ? JSON.stringify(window.__xyEx) : ''")
                if res:
                    data = json.loads(str(res))
                    break
                _t.sleep(0.5)
            if not data:
                self._log("心悦 JSONP 换取超时，改用 requests 兜底")
        except Exception as e:  # noqa: BLE001
            self._log(f"心悦 JSONP 换取异常: {e}")

        if not data:
            # 方式二：requests 兜底（Referer 需为心悦域名）
            try:
                r = requests.get(
                    "https://ams.game.qq.com/ams/userLoginSvr",
                    params={
                        "a": "qcCodeToOpenId",
                        "qc_code": code,
                        "appid": XINYUE_OAUTH_APPID,
                        "redirect_uri": XINYUE_OAUTH_REDIRECT_URI,
                    },
                    headers={"Referer": "https://xinyue.qq.com/"},
                    timeout=15,
                )
                m = re.search(r"\{.*\}", r.text or "", re.S)
                if m:
                    data = json.loads(m.group(0))
            except Exception as e:  # noqa: BLE001
                self._log(f"心悦 requests 换取异常: {e}")

        try:
            self._log(f"心悦 code 换取结果: iRet={data.get('iRet')} keys={list(data.keys())}")
            openid = str(data.get("openid") or data.get("openId") or "")
            token = str(data.get("access_token") or data.get("accessToken") or "")
            if not openid:
                inner = data.get("data") if isinstance(data.get("data"), dict) else {}
                openid = str(inner.get("openid") or inner.get("openId") or "")
                token = token or str(inner.get("access_token") or inner.get("accessToken") or "")
            if openid and token:
                # 心悦活动校验与 BGW 接口读取 lr.openid + lr.xinyue_access_token
                lr.openid = openid
                lr.xinyue_openid = openid
                lr.xinyue_access_token = token
                self._log(f"心悦 OAuth 成功: openid_len={len(openid)} token_len={len(token)}")
            else:
                self._log(f"心悦 code 换取未包含 openid/token: {str(data)[:160]}")
        except Exception as e:  # noqa: BLE001
            self._log(f"心悦 code 换取结果解析异常: {e}")
        return lr

    def _finish_openid_oauth(
        self,
        browser: MobileBrowser,
        lr: LoginResult,
        appid: str,
        redirect_uri: str,
        field_names: tuple[str, ...],
        label: str,
        referer: str = "",
    ) -> LoginResult:
        """通用 QQ Connect OAuth 收尾：等 qc_redirect 回调拿 code，再换 openid/access_token。"""
        import re
        import time as _t
        from urllib.parse import parse_qs, urlparse

        import requests

        deadline = _t.time() + 90
        last_action = 0.0
        url = ""
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if "code=" in url and (
                "qc_redirect" in url or "milo.qq.com" in url or "iwan.qq.com" in url or "supercore.qq.com" in url
            ):
                break
            if (
                "xui.ptlogin2" not in url
                and "ptlogin2.qq.com" not in url
                and "graph.qq.com" not in url
                and _t.time() - last_action >= 3
            ):
                res = self._click_authorize(browser)
                self._log(f"{label}授权确认页处理: {res} | url={url[:120]}")
                last_action = _t.time()
            _t.sleep(1.0)

        qs = parse_qs(urlparse(url).query)
        code = (qs.get("code") or [""])[0]
        if not code:
            self._log(f"{label} OAuth 未拿到 code，当前 url={url[:160]}")
            return lr
        self._log(f"{label} OAuth 已拿到 code，开始换取 openid/access_token")
        data: dict = {}
        try:
            js = (
                "(function(){var code=%s;window.__djcOauthEx=null;window.djcOauthCb=function(o){window.__djcOauthEx=o;};"
                "var s=document.createElement('script');"
                "s.src='https://ams.game.qq.com/ams/userLoginSvr?a=qcCodeToOpenId&qc_code='+encodeURIComponent(code)"
                "+'&appid=%s&redirect_uri='+encodeURIComponent(%s)+'&callback=djcOauthCb&_='+Date.now();"
                "document.body.appendChild(s);return 'jsonp_started';})()"
                % (json.dumps(code), json.dumps(appid), json.dumps(redirect_uri))
            )
            self._log(f"{label} JSONP 发起: {browser.eval_js(js)}")
            deadline2 = _t.time() + 12
            while _t.time() < deadline2:
                _raise_if_stopped()
                res = browser.eval_js("window.__djcOauthEx ? JSON.stringify(window.__djcOauthEx) : ''")
                if res:
                    data = json.loads(str(res))
                    break
                _t.sleep(0.5)
            if not data:
                self._log(f"{label} JSONP 换取超时，改用 requests 兜底")
        except Exception as e:  # noqa: BLE001
            self._log(f"{label} JSONP 换取异常: {e}")

        if not data:
            try:
                headers = {"Referer": referer} if referer else None
                r = requests.get(
                    "https://ams.game.qq.com/ams/userLoginSvr",
                    params={"a": "qcCodeToOpenId", "qc_code": code, "appid": appid, "redirect_uri": redirect_uri},
                    headers=headers,
                    timeout=15,
                )
                m = re.search(r"\{.*\}", r.text or "", re.S)
                if m:
                    data = json.loads(m.group(0))
            except Exception as e:  # noqa: BLE001
                self._log(f"{label} requests 换取异常: {e}")

        try:
            self._log(f"{label} code 换取结果: iRet={data.get('iRet')} keys={list(data.keys())}")
            openid = str(data.get("openid") or data.get("openId") or "")
            token = str(data.get("access_token") or data.get("accessToken") or "")
            if not openid:
                inner = data.get("data") if isinstance(data.get("data"), dict) else {}
                openid = str(inner.get("openid") or inner.get("openId") or "")
                token = token or str(inner.get("access_token") or inner.get("accessToken") or "")
            if openid and token:
                for field in field_names:
                    setattr(lr, field, openid if field.endswith("openid") else token)
                self._log(f"{label} OAuth 成功: openid_len={len(openid)} token_len={len(token)}")
            else:
                self._log(f"{label} code 换取未包含 openid/token: {str(data)[:160]}")
        except Exception as e:  # noqa: BLE001
            self._log(f"{label} code 换取结果解析异常: {e}")
        return lr

    def _finish_jinggai_oauth(self, browser: MobileBrowser, lr: LoginResult) -> LoginResult:
        """井盖杯 OAuth 收尾：等待 milo qc_redirect -> dnf qccallback 自行 codeToSession 并写入 openid/access_token。"""
        import time as _t

        deadline = _t.time() + 90
        last_action = 0.0
        last_log = 0.0
        mappings = [("openid", "common_openid"), ("access_token", "common_access_token")]
        cookie_urls = ("https://dnf.qq.com/", LOGIN_URL_TABLE["jinggai"][2])
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if lr.common_openid and lr.common_access_token:
                break
            for cookie_url in cookie_urls:
                self._collect_cookies_once(browser, lr, mappings, cookie_url=cookie_url)
                if lr.common_openid and lr.common_access_token:
                    break
            if lr.common_openid and lr.common_access_token:
                break
            in_callback_chain = "qc_redirect" in url or "qccallback" in url or "milo.qq.com" in url
            if (
                not in_callback_chain
                and "xui.ptlogin2" not in url
                and "ptlogin2.qq.com" not in url
                and "graph.qq.com" not in url
                and "dnf.qq.com/cp/" not in url
                and _t.time() - last_action >= 3
            ):
                res = self._click_authorize(browser)
                self._log(f"井盖杯授权确认页处理: {res} | url={url[:120]}")
                last_action = _t.time()
            if _t.time() - last_log >= 5:
                page_txt = ""
                if in_callback_chain:
                    try:
                        page_txt = str(
                            browser.eval_js(
                                "(((document.querySelector('#m_error')||{}).innerText||'')+'|'+"
                                "((document.body&&document.body.innerText)||'')).replace(/\\s+/g,' ').slice(0,120)"
                            )
                            or ""
                        )
                    except Exception:  # noqa: BLE001
                        page_txt = ""
                self._log(f"井盖杯 OAuth 等待回调写入登录态... url={url[:140]} txt={page_txt}")
                last_log = _t.time()
            _t.sleep(0.5)
        if lr.common_openid and lr.common_access_token:
            self._log(f"井盖杯 OAuth 成功: openid_len={len(lr.common_openid)} token_len={len(lr.common_access_token)}")
        else:
            self._log(f"井盖杯 OAuth 未拿到登录态，当前 url={str(browser.current_url or '')[:160]}")
        return lr

    def _finish_iwan_oauth(self, browser: MobileBrowser, lr: LoginResult) -> LoginResult:
        """爱玩登录收尾：让 qqcallback 页面自行用 code 换取并写入 vqq_openid/vqq_access_token。"""
        import time as _t

        deadline = _t.time() + 75
        last_log = 0.0
        mappings = [("vqq_openid", "iwan_openid"), ("vqq_access_token", "iwan_access_token")]
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if lr.iwan_openid and lr.iwan_access_token:
                break
            for cookie_url in ("https://iwan.qq.com/g/gift", "https://iwan.qq.com/"):
                self._collect_cookies_once(browser, lr, mappings, cookie_url=cookie_url)
                if lr.iwan_openid and lr.iwan_access_token:
                    break
            if lr.iwan_openid and lr.iwan_access_token:
                break
            if _t.time() - last_log >= 5:
                self._log(f"爱玩 OAuth 等待回调写入登录态... url={url[:140]}")
                last_log = _t.time()
            _t.sleep(0.5)
        if lr.iwan_openid and lr.iwan_access_token:
            self._log(f"爱玩 OAuth 成功: openid_len={len(lr.iwan_openid)} token_len={len(lr.iwan_access_token)}")
        else:
            self._log(f"爱玩 OAuth 未拿到登录态，当前 url={str(browser.current_url or '')[:160]}")
        return lr

    def _finish_supercore_oauth(self, browser: MobileBrowser, lr: LoginResult) -> LoginResult:
        """超享玩登录收尾：等待 qc_redirect -> qccallback 页面自行完成 codeToSession 并写入 openid/access_token。"""
        import time as _t

        deadline = _t.time() + 90
        last_action = 0.0
        last_log = 0.0
        mappings = [("openid", "common_openid"), ("access_token", "common_access_token")]
        while _t.time() < deadline:
            _raise_if_stopped()
            url = str(browser.current_url or "")
            if lr.common_openid and lr.common_access_token:
                break
            for cookie_url in ("https://act.supercore.qq.com/", "https://supercore.qq.com/"):
                self._collect_cookies_once(browser, lr, mappings, cookie_url=cookie_url)
                if lr.common_openid and lr.common_access_token:
                    break
            if lr.common_openid and lr.common_access_token:
                break
            in_callback_chain = (
                "qc_redirect" in url
                or "qccallback" in url
                or "milo.qq.com" in url
                or "act.supercore.qq.com/supercore" in url
            )
            if (
                not in_callback_chain
                and "xui.ptlogin2" not in url
                and "ptlogin2.qq.com" not in url
                and "graph.qq.com" not in url
                and _t.time() - last_action >= 3
            ):
                res = self._click_authorize(browser)
                self._log(f"超享玩授权确认页处理: {res} | url={url[:120]}")
                last_action = _t.time()
            if _t.time() - last_log >= 5:
                page_txt = ""
                if in_callback_chain:
                    try:
                        page_txt = str(
                            browser.eval_js(
                                "(((document.querySelector('#m_error')||{}).innerText||'')+'|'+"
                                "((document.body&&document.body.innerText)||'')).replace(/\\s+/g,' ').slice(0,120)"
                            )
                            or ""
                        )
                    except Exception:  # noqa: BLE001
                        page_txt = ""
                self._log(f"超享玩 OAuth 等待回调写入登录态... url={url[:140]} txt={page_txt}")
                last_log = _t.time()
            _t.sleep(0.5)
        if lr.common_openid and lr.common_access_token:
            self._log(f"超享玩 OAuth 成功: openid_len={len(lr.common_openid)} token_len={len(lr.common_access_token)}")
        else:
            self._log(f"超享玩 OAuth 未拿到登录态，当前 url={str(browser.current_url or '')[:160]}")
        return lr

    def _read_cookie_map(self, browser: MobileBrowser, url: str = "") -> dict:
        try:
            cookies = browser.get_cookies(url) if url else browser.get_cookies()
            return {c["name"]: c["value"] for c in cookies if c.get("name")}
        except Exception as e:  # noqa: BLE001
            self._log(f"读取 Cookie 失败: {e}")
            return {}

    def _collect_cookies_once(
        self, browser: MobileBrowser, lr: LoginResult, mappings: list[tuple[str, str]], cookie_url: str = ""
    ) -> bool:
        cookies = self._read_cookie_map(browser, url=cookie_url)
        all_filled = True
        for cookie_name, field_name in mappings:
            if getattr(lr, field_name, ""):
                continue
            val = cookies.get(cookie_name, "")
            if val:
                setattr(lr, field_name, val)
            else:
                all_filled = False
        return all_filled

    @staticmethod
    def _fill_optional_cookies(cookies: dict, lr: LoginResult, names: list[tuple[str, str]]) -> None:
        for cookie_name, field_name in names:
            if not getattr(lr, field_name, "") and cookies.get(cookie_name):
                setattr(lr, field_name, cookies[cookie_name])

    def _collect_mode_cookies(self, browser: MobileBrowser, login_mode: str, lr: LoginResult) -> None:
        # vuserid 在 PC 早已不再主动获取（恒为空），只作为可选字段顺带读取，绝不阻塞等待；
        # 先读当前落地页 Cookie（不重新加载页面），拿不到 p_skey 再后台打开 s_url 兜底。
        _, _, s_url = LOGIN_URL_TABLE.get(login_mode, LOGIN_URL_TABLE["normal"])
        mappings = [("p_skey", "p_skey"), ("vuserid", "vuserid")]
        deadline = time.time() + 2.0
        while time.time() < deadline and not lr.p_skey:
            _raise_if_stopped()
            self._fill_optional_cookies(self._read_cookie_map(browser, url=s_url), lr, mappings)
            if not lr.p_skey:
                time.sleep(0.4)
        if not lr.p_skey:
            try:
                browser.open(s_url, visible=False)
                deadline = time.time() + 4.0
                while time.time() < deadline and not lr.p_skey:
                    _raise_if_stopped()
                    self._fill_optional_cookies(self._read_cookie_map(browser, url=s_url), lr, mappings)
                    if not lr.p_skey:
                        time.sleep(0.4)
            except Exception as e:  # noqa: BLE001
                self._log(f"访问 {s_url} 获取 p_skey 失败: {e}")
        self._log(f"Cookie 采集完成 mode={login_mode} p_skey_len={len(lr.p_skey)}")

        for url, mappings in MODE_COOKIE_TARGETS.get(login_mode, []):
            try:
                browser.open(url, visible=False)
                deadline = time.time() + 12
                while time.time() < deadline:
                    _raise_if_stopped()
                    if self._collect_cookies_once(browser, lr, mappings, cookie_url=url):
                        break
                    time.sleep(0.5)
            except Exception as e:  # noqa: BLE001
                self._log(f"补齐 {login_mode} 登录态 {url} 失败: {e}")

        # 某些模式的 Cookie 可由其他域名 JS 写入，做一次兜底补齐
        if login_mode == "normal" and not lr.apps_p_skey:
            self._log("普通登录未取到 apps_p_skey，将使用 p_skey 兜底")
            lr.apps_p_skey = lr.p_skey
        if login_mode == "qzone" and not lr.apps_p_skey:
            lr.apps_p_skey = lr.p_skey

    def _do_login(self, login_mode: str, auto: bool) -> LoginResult:
        if login_mode in UNSUPPORTED_LOGIN_MODES:
            desc = self.login_mode_to_description.get(login_mode, login_mode)
            self._log(f"{self.name} 移动端不支持 {desc} 登录模式，已跳过")
            return LoginResult()
        with _LOGIN_LOCK:
            return self._do_login_locked(login_mode, auto)

    def _prime_milo_login_state(self, browser: MobileBrowser, page_url: str, label: str) -> None:
        """milo qccallback 会校验 qclogin_state Cookie，先打开活动页写入与授权 URL 一致的 state。"""
        try:
            browser.open(page_url, visible=False)
            time.sleep(1.5)
            res = browser.eval_js(
                "(function(){document.cookie='qclogin_state=STATE; path=/'; return document.cookie;})()"
            )
            self._log(f"{label}预置 qclogin_state: {str(res)[:120]}")
        except Exception as e:  # noqa: BLE001
            self._log(f"{label}预置 qclogin_state 异常: {e}")

    def _do_login_locked(self, login_mode: str, auto: bool) -> LoginResult:
        oauth_cfg = OAUTH_LOGIN_CONFIGS.get(login_mode)
        if oauth_cfg is not None:
            login_url = oauth_cfg["authorize_url"]
        else:
            login_url = get_login_url_for_mode(login_mode, style=self.LOGIN_STYLE)
        browser = MobileBrowser()
        self.browser = browser
        browser.clear_cookies()
        lr = LoginResult()
        self._hint("")
        try:
            _raise_if_stopped()
            if login_mode == self.login_mode_supercore:
                self._prime_milo_login_state(browser, LOGIN_URL_TABLE["supercore"][2], "超享玩")
            elif login_mode == self.login_mode_jinggai:
                self._prime_milo_login_state(browser, LOGIN_URL_TABLE["jinggai"][2], "井盖杯")
            auto_flow = auto
            init_mode_desc = (
                "自动登录（先试一键）"
                if (auto and self._should_try_one_key())
                else ("账密自动登录" if auto else "一键登录")
            )
            self._emit_login_context(True, login_mode, auto, mode_desc=init_mode_desc)
            browser.open(login_url, visible=True)
            time.sleep(2.0)
            self._log(f"{self.name} 登录页已打开: {self._page_info(browser)}")

            def _fill_password_loop(prefix: str) -> None:
                for attempt in range(1, 5):
                    status = self._try_fill_credentials(browser)
                    self._log(f"{prefix}第{attempt}次: {status} | {self._page_info(browser)}")
                    if status.startswith("filled"):
                        break
                    time.sleep(2.0)

            if auto:
                # 账密自动登录：只有本机一键开关开启时才先尝试手机 QQ 一键授权
                tried_one_key = self._should_try_one_key()
                if tried_one_key:
                    lr = self._try_mobile_one_key(browser, login_mode)
                else:
                    self._log("本机一键登录开关未开启，直接使用账密自动登录")
                if not lr.skey:
                    self._emit_login_context(True, login_mode, auto=True, mode_desc="账密自动登录", notify=False)
                    self._hint("")
                    if tried_one_key:
                        self._log("一键登录未完成，回退到账号密码自动登录")
                        browser.open(login_url, visible=True)
                        time.sleep(2.0)
                    _fill_password_loop("自动填表")
            else:
                # 手机端 qr_login（界面显示「一键登录」）：始终先尝试手机 QQ 一键授权，不受公共开关限制
                lr = self._try_mobile_one_key(browser, login_mode)
                if not lr.skey:
                    self._hint("")
                    if self.account and self.password:
                        # 配置了账密：回退账密自动填表登录（允许轮询期间自动重提交）
                        auto_flow = True
                        self._log("一键授权未完成，按配置回退到账号密码自动登录")
                        self._emit_login_context(True, login_mode, auto=True, mode_desc="账密兜底登录", notify=False)
                        browser.open(login_url, visible=True)
                        time.sleep(2.0)
                        _fill_password_loop("一键失败后账密填表")
                    else:
                        # 未配置密码：保留网页转人工手动登录
                        self._log("一键授权未完成且未填写密码，请在下方网页手动完成登录")
                        self._emit_login_context(True, login_mode, auto=False, mode_desc="手动网页登录", notify=False)
                        browser.open(login_url, visible=True)
                        time.sleep(2.0)
                        self._hint("请手动完成登录（完成后自动切回）")

            deadline = time.time() + self.LOGIN_WAIT_SECONDS
            last_log = 0.0
            last_hint = ""
            resubmit_count = 0
            resubmit_at = time.time() + 15
            blank_since = None
            blank_reload_count = 0
            while time.time() < deadline and not lr.skey:
                _raise_if_stopped()
                # 显式按 .qq.com 域名读 Cookie：不依赖当前页面 URL（避免落在空白页/错误页/跳转中间页时读不到 skey）
                try:
                    cookie_list = browser.get_cookies("https://qq.com/")
                except Exception as e:  # noqa: BLE001
                    cookie_list = []
                    self._log(f"读取 Cookie 异常: {e}")
                ck = {c["name"]: c["value"] for c in cookie_list}
                if ck.get("skey") and ck.get("uin"):
                    lr.uin = ck.get("uin", "")
                    lr.skey = ck["skey"]
                    break
                # 若页面长期停留在 about:blank（如 loadUrl 被吞或历史回退到空白页），最多自动重开登录页 2 次自救
                try:
                    cur_url = str(browser.current_url or "")
                except Exception:  # noqa: BLE001
                    cur_url = ""
                if cur_url in ("", "about:blank"):
                    if blank_since is None:
                        blank_since = time.time()
                    elif time.time() - blank_since > 10 and blank_reload_count < 2:
                        blank_reload_count += 1
                        self._log(f"页面连续空白超过10秒，重新加载登录页（第{blank_reload_count}次）...")
                        browser.open(login_url, visible=True)
                        blank_since = time.time()
                else:
                    blank_since = None
                if time.time() - last_log >= 5:
                    info = self._page_info(browser)
                    cks_desc = ",".join(f"{c.get('name')}@{c.get('domain')}" for c in cookie_list[:15])
                    self._log(f"等待登录完成... {info} | qq_cookies=[{cks_desc}]")
                    hint = ""
                    if '"cap":true' in info:
                        hint = "需要完成滑块/选图验证，请在下方页面操作"
                    elif '"ver":true' in info or any(
                        kw in info for kw in ("登录验证", "短信验证码", "请输入验证码", "进行登录验证")
                    ):
                        hint = "需要短信/安全验证，请在下方页面输入验证码并确定"
                    elif '"pwd":true' in info and '"u_in":true' in info and auto_flow and lr.skey == "":
                        pass
                    if hint != last_hint:
                        last_hint = hint
                        self._hint(hint)
                        if hint:
                            self._log(hint)
                    if hint:
                        # 需要用户操作时，延长重新提交的计时，避免与用户操作冲突
                        resubmit_at = max(resubmit_at, time.time() + 15)
                    elif (
                        auto_flow
                        and resubmit_count < 3
                        and time.time() > resubmit_at
                        and '"pwd":true' in info
                        and '"cap":false' in info
                        and '"ver":false' in info
                    ):
                        # 验证码弹窗被关闭/失败后页面会退回密码表单，重新提交一次账密
                        resubmit_count += 1
                        st = self._try_fill_credentials(browser)
                        self._log(f"页面已回到登录表单且未登录，重新提交账密第{resubmit_count}次: {st}")
                        resubmit_at = time.time() + 20
                    last_log = time.time()
                time.sleep(1.0)

            self._hint("")
            if not lr.skey:
                self._log(f"移动端登录超时未获取到 skey（mode={login_mode}, auto={auto}）")
                # 与 PC 端契约一致：登录失败抛异常，避免调用方把空 uin/skey 当成功结果落盘
                raise TimeoutError(f"移动端登录超时未获取到 skey（mode={login_mode}, auto={auto}）")
            self._log(f"获取到 uin/skey（uin 尾号 {lr.uin[-4:]}），登录页切换到后台继续收尾")
            # 拿到 skey 立即隐藏 WebView 切回 App，不再让用户盯着 s_url 白屏/落地页等后续 Cookie 采集
            try:
                browser.hide()
            except Exception:  # noqa: BLE001
                pass
            if login_mode == self.login_mode_djc:
                return self._finish_djc_oauth(browser, lr)
            if login_mode == self.login_mode_xinyue:
                return self._finish_xinyue_oauth(browser, lr)
            if login_mode == self.login_mode_jinggai:
                return self._finish_jinggai_oauth(browser, lr)
            if login_mode == self.login_mode_iwan:
                return self._finish_iwan_oauth(browser, lr)
            if login_mode == self.login_mode_supercore:
                return self._finish_supercore_oauth(browser, lr)
            time.sleep(2.0)  # 等待跳转 s_url 落地并写入 p_skey
            self._collect_mode_cookies(browser, login_mode, lr)
            return lr
        finally:
            self._emit_login_context(False)
            self._hint("")
            try:
                browser.quit()
            except Exception:  # noqa: BLE001
                pass
            self.browser = None

    def login(self, account, password, login_mode: str, name="") -> LoginResult:
        self.name = name
        self.account = account or ""
        self.password = password or ""
        self._log(f"{name} 移动端账密自动登录开始（{self.login_mode_to_description.get(login_mode, login_mode)}）")
        return self._do_login(login_mode, auto=True)

    def qr_login(self, login_mode: str, name="", account="") -> LoginResult:
        # 移动端 qr_login 在界面显示为「一键登录」：优先一键授权，有账密回退账密、无密码转手动网页
        self.name = name
        self.account = account or ""
        self.password = ""
        try:
            import config as config_mod

            for acc_cfg in config_mod.config().account_configs:
                if acc_cfg.name == name:
                    if not self.account:
                        self.account = str(acc_cfg.account_info.account or "")
                    self.password = str(acc_cfg.account_info.password or "")
                    break
        except Exception:  # noqa: BLE001
            pass
        self._log(f"{name} 移动端一键登录开始（{self.login_mode_to_description.get(login_mode, login_mode)}）")
        return self._do_login(login_mode, auto=False)

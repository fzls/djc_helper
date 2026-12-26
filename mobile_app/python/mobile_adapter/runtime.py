"""移动端运行编排与 dart/HTTP 桥接命令处理。"""
from __future__ import annotations

import json
import os
import threading
import toml
from concurrent.futures import ThreadPoolExecutor, as_completed

from .bridge import call, get_bridge
from .platform import _atomic_write_text

_STATE = {"running": False, "last_result": None, "error": ""}
_STATE_LOCK = threading.Lock()


def _is_runnable_account(a) -> bool:
    """启用（含安全模式/运行环境过滤）且已有登录态，或账密模式已填写账号密码（可触发自动登录）。"""
    if not a.is_enabled():
        return False
    ai = a.account_info
    if ai.has_login():
        return True
    return a.login_mode == "auto_login" and bool(ai.account and ai.password)


def _config_path() -> str:
    return os.path.join(os.getcwd(), "config.toml")


def _empty_config_dict() -> dict:
    from config import Config
    from data_struct import to_raw_type

    cfg = Config()
    cfg.account_configs = []
    return json.loads(json.dumps(to_raw_type(cfg)))


def cmd_config_get(params: dict) -> dict:
    path = _config_path()
    if not os.path.isfile(path):
        return _empty_config_dict()
    try:
        return toml.load(path)
    except Exception as e:  # noqa: BLE001
        raise RuntimeError(f"读取 config.toml 失败: {e}") from e


def cmd_config_save(params: dict) -> dict:
    raw = params.get("raw")
    if not isinstance(raw, dict):
        raise ValueError("config.save 需要 raw dict")
    # 用独立 Config 副本校验，避免污染全局 g_config 或触发 pause_and_exit
    import config as config_mod

    old_flag = config_mod.g_exit_on_check_error
    config_mod.g_exit_on_check_error = False
    try:
        check = config_mod.Config()
        check.auto_update_config(raw)
    finally:
        config_mod.g_exit_on_check_error = old_flag
    _atomic_write_text(_config_path(), toml.dumps(raw))
    import config as config_mod

    config_mod.load_config(reset_before_load=True)
    return {"ok": True}


def cmd_config_switches(params: dict) -> dict:
    import activity_switches

    return {
        "active": activity_switches.act_category_to_act_desc_switch_list,
        "expired": activity_switches.expired_act_category_to_act_desc_switch_list,
    }


def cmd_runtime_status(params: dict) -> dict:
    with _STATE_LOCK:
        return dict(_STATE)


def _select_accounts(cfg, params: dict) -> list:
    """选择待运行账号：accountIndex / accountIndexes / accountName，否则全部启用账号。"""
    accounts = cfg.account_configs
    if params.get("accountIndex") is not None:
        idx = int(params["accountIndex"])
        if not (0 <= idx < len(accounts)):
            raise ValueError(f"账号下标 {idx} 越界（共 {len(accounts)}）")
        account = accounts[idx]
        if not _is_runnable_account(account):
            raise ValueError(f"账号 {account.name} 未启用或未配置可用的登录信息")
        return [account]
    if params.get("accountIndexes") is not None:
        selected = []
        for raw_idx in params["accountIndexes"]:
            idx = int(raw_idx)
            if not (0 <= idx < len(accounts)):
                raise ValueError(f"账号下标 {idx} 越界（共 {len(accounts)}）")
            account = accounts[idx]
            if _is_runnable_account(account):
                selected.append(account)
        if not selected:
            raise ValueError("所选账号均不可运行")
        return selected
    if params.get("accountName"):
        for account in accounts:
            if account.name == params["accountName"] and _is_runnable_account(account):
                return [account]
        raise ValueError(f"未找到可用账号: {params['accountName']}")
    selected = [a for a in accounts if _is_runnable_account(a)]
    if getattr(cfg.common, "run_first_account_only", False):
        selected = selected[:1]
    return selected


def _ensure_login(account, common_cfg) -> tuple:
    """确保账号有可用登录态：优先本地缓存 skey，否则按 login_mode 走一次移动端登录。"""
    import djc_helper

    if account.login_mode == account.login_mode_by_hand:
        # v1 不支持 by_hand，自动迁移为 qr_login
        account.login_mode = account.login_mode_qr_login
    helper = djc_helper.DjcHelper(account, common_cfg, None)
    if account.account_info.has_login() and account.account_info.skey:
        return True, "使用本地缓存的登录态"
    ai = account.account_info
    if account.login_mode == account.login_mode_auto_login and not (ai.account and ai.password):
        return False, "未登录且未配置账号密码"
    call("runtime.log", {"level": "INFO", "text": f"[{account.name}] 尚未登录，开始移动端登录流程..."}, timeout=15)
    try:
        if account.login_mode == account.login_mode_qr_login:
            helper.update_skey_qr_login()
        else:
            helper.update_skey_auto_login()
    except Exception as e:
        return False, f"登录异常: {e!r}"
    if account.account_info.has_login() and account.account_info.skey:
        return True, "登录成功"
    return False, "登录未完成（可能需要人工完成验证码或超时）"


def _run_one_account(account, common_cfg, buy_info) -> dict:
    """单账号串行执行其全部活动（多账号之间由线程池并发）。"""
    import copy

    import djc_helper

    # 每账号独立副本，避免并发修改共享的配置对象
    acc = copy.deepcopy(account)
    common = copy.deepcopy(common_cfg)
    buy = copy.deepcopy(buy_info)
    out = {"account": acc.name, "ok": True, "activities": []}

    helper = djc_helper.DjcHelper(acc, common, buy)
    acts = helper.get_activity_funcs_to_run(buy)
    call("runtime.log", {"level": "INFO", "text": f"[{acc.name}] 待运行活动 {len(acts)} 个"}, timeout=30)
    for act_name, act_func in acts:
        call("runtime.log", {"level": "INFO", "text": f"[{acc.name}] 开始活动: {act_name}"}, timeout=30)
        try:
            djc_helper.run_act(acc, common, buy, act_name, act_func.__name__)
            out["activities"].append({"act": act_name, "ok": True})
        except Exception as e:
            call("runtime.log", {"level": "ERROR", "text": f"[{acc.name}] 活动 {act_name} 失败: {e}"}, timeout=30)
            out["activities"].append({"act": act_name, "ok": False, "error": str(e)})
    out["ok"] = all(x["ok"] for x in out["activities"]) if out["activities"] else True
    return out


def _run_accounts(params: dict | None = None) -> dict:
    import config as config_mod
    import djc_helper  # noqa: F401
    from dao import BuyInfo
    from main_def import get_user_buy_info
    from util import uin2qq

    params = params or {}
    config_mod.load_config(reset_before_load=True)
    cfg = config_mod.config()
    accounts = _select_accounts(cfg, params)
    if not accounts:
        return {"ok": False, "message": "没有有效账号，请先在配置界面添加账号并登录"}

    # 1) 确保各账号登录态（共享一块 WebView，登录锁内部串行）
    ready_accounts = []
    results = []
    for account in accounts:
        ok, msg = _ensure_login(account, cfg.common)
        call("runtime.log", {"level": "INFO" if ok else "WARN", "text": f"[{account.name}] {msg}"}, timeout=15)
        if ok:
            ready_accounts.append(account)
        else:
            results.append({"account": account.name, "ok": False, "error": msg, "activities": []})
    if not ready_accounts:
        return {"ok": False, "message": "所有账号均未完成登录", "accounts": results}

    # 2) 一次性查询付费信息（与 PC get_user_buy_info(cfg.get_qq_accounts()) 一致）
    qq_accounts = []
    for a in ready_accounts:
        try:
            qq = uin2qq(a.account_info.uin)
            if qq:
                qq_accounts.append(qq)
        except Exception:
            pass
    try:
        buy_info = get_user_buy_info(qq_accounts) if qq_accounts else BuyInfo()
    except Exception as e:
        call("runtime.log", {"level": "WARN", "text": f"付费信息查询失败，按未付费继续: {e}"}, timeout=10)
        buy_info = BuyInfo()

    # 3) 多账号并发（同账号内活动串行）；parallel=false 可强制串行排查
    parallel = params.get("parallel", True)
    max_workers = int(params.get("maxWorkers") or min(4, len(ready_accounts)))
    if len(ready_accounts) == 1 or not parallel or max_workers <= 1:
        for a in ready_accounts:
            try:
                results.append(_run_one_account(a, cfg.common, buy_info))
            except Exception as e:
                results.append({"account": a.name, "ok": False, "error": str(e), "activities": []})
    else:
        with ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="djc-acct") as pool:
            futs = {pool.submit(_run_one_account, a, cfg.common, buy_info): a for a in ready_accounts}
            for fut in as_completed(futs):
                a = futs[fut]
                try:
                    results.append(fut.result())
                except Exception as e:
                    call("runtime.log", {"level": "ERROR", "text": f"[{a.name}] 运行异常: {e}"}, timeout=30)
                    results.append({"account": a.name, "ok": False, "error": str(e), "activities": []})

    ok_accounts = sum(1 for r in results if r.get("ok"))
    return {
        "ok": True,
        "account_count": len(ready_accounts),
        "ok_accounts": ok_accounts,
        "accounts": results,
    }


def cmd_runtime_start(params: dict) -> dict:
    with _STATE_LOCK:
        if _STATE["running"]:
            return {"ok": False, "message": "已有任务在运行"}
        _STATE["running"] = True
        _STATE["error"] = ""
    try:
        result = _run_accounts(params)
        with _STATE_LOCK:
            _STATE["last_result"] = result
        return result
    except Exception as e:  # noqa: BLE001
        with _STATE_LOCK:
            _STATE["error"] = str(e)
        call("runtime.log", {"level": "ERROR", "text": f"运行失败: {e}"}, timeout=10)
        return {"ok": False, "error": str(e)}
    finally:
        with _STATE_LOCK:
            _STATE["running"] = False


def cmd_debug_djc_probe(params: dict) -> dict:
    """P0 诊断：真机验证 djc_helper 导入、DjcHelper 构造与活动注册表（不发起网络）。"""
    import config as config_mod
    import dao
    import djc_helper

    config_mod.load_config(reset_before_load=True)
    cfg = config_mod.config()
    if cfg.account_configs:
        acc = cfg.account_configs[0]
    else:
        acc = config_mod.AccountConfig()
        acc.auto_update_config({})  # 触发 on_config_update，补齐 sDeviceID 等派生字段
    helper = djc_helper.DjcHelper(acc, cfg.common, dao.BuyInfo())
    acts = helper.get_activity_funcs_to_run(dao.BuyInfo())
    return {"ok": True, "activities": [name for name, _ in acts], "count": len(acts)}


def cmd_debug_page_probe(params: dict) -> dict:
    """打开指定 URL，回传页面标题、可见输入框/按钮与 HTML 片段，用于校准移动端登录选择器。"""
    import time

    from .browser import MobileBrowser

    url = str(params.get("url") or "")
    wait_s = float(params.get("wait", 8))
    browser = MobileBrowser()
    info: dict = {"requested_url": url}
    try:
        browser.open(url)
        time.sleep(wait_s)
        info["url"] = browser.current_url
        try:
            info["title"] = browser.eval_js("document.title")
            info["inputs"] = browser.eval_js(
                "JSON.stringify(Array.from(document.querySelectorAll('input')).map(e=>({id:e.id,name:e.name,type:e.type,ph:e.placeholder,value:e.value&&e.type==='checkbox'?e.value:''})))"
            )
            info["buttons"] = browser.eval_js(
                "JSON.stringify(Array.from(document.querySelectorAll('a,button,input[type=submit],input[type=button]')).filter(e=>e.offsetWidth||e.offsetHeight).slice(0,80).map(e=>({id:e.id,tag:e.tagName,text:(e.innerText||e.value||'').trim().slice(0,24),href:(e.getAttribute('href')||'').slice(0,120)})))"
            )
            info["html"] = browser.eval_js("document.documentElement.outerHTML.slice(0,6000)")
        except Exception as e:  # noqa: BLE001
            info["eval_error"] = str(e)
        info["cookies"] = [c["name"] for c in browser.get_cookies()]
    finally:
        browser.quit()
    return info


def cmd_debug_login(params: dict) -> dict:
    """直接跑一次移动端 QQLogin 登录流程，用于真机联调并返回脱敏摘要。"""
    import config as config_mod
    import qq_login as mobile_qq

    config_mod.load_config(reset_before_load=True)
    cfg = config_mod.config()
    idx = int(params.get("index", 0))
    if not (0 <= idx < len(cfg.account_configs)):
        return {"ok": False, "error": f"账号下标 {idx} 越界（共 {len(cfg.account_configs)}）"}
    acc = cfg.account_configs[idx]
    ai = acc.account_info
    login_mode = str(params.get("login_mode") or acc.login_mode or "auto_login")
    pt_mode = str(params.get("pt_mode") or "normal")
    ql = mobile_qq.QQLogin(cfg.common, window_index=1)
    try:
        if login_mode == "qr_login":
            lr = ql.qr_login(pt_mode, name=acc.name, account=ai.account)
        else:
            lr = ql.login(ai.account, ai.password, pt_mode, name=acc.name)
        summary = {
            "uin_set": bool(lr.uin),
            "uin_tail": str(lr.uin)[-4:] if lr.uin else "",
            "skey_len": len(lr.skey or ""),
            "p_skey_len": len(lr.p_skey or ""),
            "apps_p_skey_len": len(lr.apps_p_skey or ""),
            "openid_len": len(lr.openid or ""),
            "access_token_len": len(lr.common_access_token or ""),
            "vuserid_set": bool(lr.vuserid),
        }
        return {"ok": bool(lr.skey), "account": acc.name, "login_mode": login_mode, "pt_mode": pt_mode, "summary": summary}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": repr(e)}


def cmd_debug_run_js(params: dict) -> dict:
    """打开 URL（默认隐藏）→ 等待 → 执行给定 JS → 等待 after 秒后回报 URL/title/Cookie 列表。

    用于联调登录页交互，无需改代码重打包即可试验不同 JS 策略。
    """
    import time

    from .browser import MobileBrowser

    url = str(params.get("url") or "")
    wait = float(params.get("wait", 4))
    js = str(params.get("js") or "")
    after = float(params.get("after", 4))
    browser = MobileBrowser()
    out: dict = {"name": params.get("name", "")}
    try:
        if params.get("clear", True):
            browser.clear_cookies()
        if url:
            browser.open(url)
            time.sleep(wait)
        out["js_result"] = browser.eval_js(js) if js else None
        if after > 0:
            time.sleep(after)
        if params.get("post_js"):
            out["post_result"] = browser.eval_js(str(params["post_js"]))
        out["url"] = browser.current_url
        out["title"] = browser.eval_js("document.title")
        out["page"] = browser.eval_js(
            "JSON.stringify({u:location.href,"
            "err:((document.querySelector('#error_message')||{}).innerText||'').slice(0,120),"
            "errcls:((document.querySelector('#error_tips')||{}).className||''),"
            "cap:(function(){var e=document.querySelector('#cap_iframe')||document.querySelector('#new_vcode');return !!e&&!!(e.offsetWidth||e.offsetHeight);})(),"
            "loading:!!document.querySelector('#loading')})"
        )
        out["cookies"] = {c["name"]: len(c["value"]) for c in browser.get_cookies()}
        return out
    except Exception as e:  # noqa: BLE001
        out["error"] = repr(e)
        return out
    finally:
        browser.quit()


def cmd_debug_hint(params: dict) -> dict:
    """调试用：直接展示/清除登录页提示横幅（用于验证提示 UI）。"""
    text = str(params.get("text") or "")
    if text:
        try:
            call("browser.show", {}, timeout=10)
        except Exception:
            pass
    call("ui.hint", {"text": text}, timeout=10)
    return {"ok": True, "text": text}


def register_handlers() -> None:
    bridge = get_bridge()
    bridge.register("config.get", cmd_config_get)
    bridge.register("config.save", cmd_config_save)
    bridge.register("config.switches", cmd_config_switches)
    bridge.register("runtime.start", cmd_runtime_start)
    bridge.register("runtime.status", cmd_runtime_status)
    bridge.register("debug.djcProbe", cmd_debug_djc_probe)
    bridge.register("debug.pageProbe", cmd_debug_page_probe)
    bridge.register("debug.runJs", cmd_debug_run_js)
    bridge.register("debug.login", cmd_debug_login)
    bridge.register("debug.hint", cmd_debug_hint)


def run_forever() -> None:
    bridge = get_bridge()
    register_handlers()
    port = bridge.start_command_server()
    bridge.notify_ready(port)
    call("runtime.log", {"level": "INFO", "text": f"Python 运行时就绪，命令端口 {port}"}, timeout=10)
    bridge.wait_forever()

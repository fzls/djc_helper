"""移动端运行编排与 dart/HTTP 桥接命令处理。"""

from __future__ import annotations

import copy
import json
import os
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

import toml

from .bridge import call, get_bridge
from .platform import _atomic_write_text

_STATE = {"running": False, "last_result": None, "error": "", "stopping": False}
_STATE_LOCK = threading.Lock()
_STOP_EVENT = threading.Event()

# 由 Config/AccountConfig 动态生成、无需落盘的字段（与 PC config_ui.remove_dynamic_attrs 对齐并额外清理派生字段）
_DYNAMIC_ACCOUNT_ATTRS = ("sDjcSign", "sDeviceID", "aes_key", "rsa_public_key_file", "g_tk")
_DYNAMIC_COMMON_ATTRS = ("account_count", "netdisk_link_for_report")

_EXTERNAL_LINKS = {
    "payGuide": "https://docs.qq.com/doc/DYnRISFNOdW12VGZG",
    "usageGuide": "https://docs.qq.com/doc/DYlVIU29ZRk9rbFpL",
    "usageVideo": "https://space.bilibili.com/1851177",
    "joinGroup": "https://docs.qq.com/doc/DYlFkaHdjTEp0dUZv",
    "telegram": "https://t.me/djc_helper",
    "tokenDoc": "https://docs.qq.com/doc/DYmN0UldUbmxITkFj",
    "dnfBbsCookieDoc": "https://docs.qq.com/doc/DYlVnT1ZVVUlKYWpJ",
    "colgCookieDoc": "https://docs.qq.com/doc/DYnZXenZRbkxWbE1O",
}

# 付费相关常量（与 PC config_ui.py 保持一致；config_ui 含 Qt 依赖，移动端不导入）
CHECK_RESULT_OK = "检查通过"
PAY_RESULT_OK = "操作成功"
PAY_ITEM_AUTO_UPDATER = "自动更新DLC"
PAY_ITEM_NAMES = [
    "按月付费1个月",
    "按月付费2个月",
    "按月付费3个月",
    "按月付费6个月",
    "按月付费12个月",
    PAY_ITEM_AUTO_UPDATER,
]
PAY_ITEM_MONEY_MAP = {
    PAY_ITEM_AUTO_UPDATER: 10.24,
    "按月付费1个月": 5,
    "按月付费2个月": 10,
    "按月付费3个月": 15,
    "按月付费6个月": 30,
    "按月付费12个月": 60,
}
PAY_TYPE_NAMES = ["支付宝", "微信支付", "QQ钱包"]
PAY_TYPE_NAME_TO_TYPE = {"支付宝": "alipay", "QQ钱包": "qqpay", "微信支付": "wxpay"}

# Android 安装包分发命名约定（后续发版上传 alist / GitHub Release 时保持同名）
ANDROID_APK_ALIST_NAME_TEMPLATE = "DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk"
ANDROID_APK_GITHUB_ASSET_NAME = "djc_helper_mobile.apk"


def _bridge_log(level: str, text: str, timeout: float = 15) -> None:
    try:
        call("runtime.log", {"level": level, "text": text}, timeout=timeout)
    except Exception:
        pass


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


def _read_config_raw() -> dict:
    path = _config_path()
    if not os.path.isfile(path):
        return {}
    try:
        raw = toml.load(path)
    except Exception as e:  # noqa: BLE001
        raise RuntimeError(f"读取 config.toml 失败: {e}") from e
    return raw if isinstance(raw, dict) else {}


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


def _normalize_config(raw: dict):
    """基于 raw dict 构造独立 Config 副本（不修改全局 g_config，且避免 run_first_account_only 截断账号）。"""
    import config as config_mod

    work = copy.deepcopy(raw) if isinstance(raw, dict) else {}
    for acc_raw in work.get("account_configs") or []:
        if not isinstance(acc_raw, dict):
            continue
        ops = acc_raw.get("xinyue_app_operations")
        if isinstance(ops, list):
            for op in ops:
                if isinstance(op, dict):
                    body = op.get("encrypted_raw_http_body")
                    if isinstance(body, str) and body.strip() == "":
                        op["encrypted_raw_http_body"] = []
    keep_run_first_only = False
    common_raw = work.get("common")
    if isinstance(common_raw, dict) and common_raw.get("run_first_account_only"):
        keep_run_first_only = True
        common_raw = dict(common_raw)
        common_raw["run_first_account_only"] = False
        work["common"] = common_raw

    old_flag = config_mod.g_exit_on_check_error
    config_mod.g_exit_on_check_error = False
    try:
        cfg = config_mod.Config()
        cfg.auto_update_config(work)
    finally:
        config_mod.g_exit_on_check_error = old_flag

    if keep_run_first_only:
        cfg.common.run_first_account_only = True
    return cfg


def _apply_display_defaults_to_account(acc, save_mode: bool = False) -> None:
    import config_defaults

    config_defaults.fill_default_djc_exchange_items(acc)
    config_defaults.fill_default_xinyue_exchange_items(acc, remove_fake_id_items=save_mode)
    config_defaults.fill_default_xinyue_app_operations(acc)
    config_defaults.fill_default_chronicle_exchange_items(acc.dnf_helper_info)
    config_defaults.fill_default_comic_exchange_items(acc.comic)


def _apply_display_defaults(cfg, save_mode: bool = False) -> None:
    for acc in cfg.account_configs:
        _apply_display_defaults_to_account(acc, save_mode=save_mode)


def _config_check_error(cfg) -> str:
    name_to_index: dict[str, int] = {}
    for _idx, account in enumerate(cfg.account_configs):
        idx = _idx + 1
        if len(account.name) == 0:
            return f"第{idx}个账号未设置名称，请确保已填写对应账号配置的name"
        if account.login_mode == account.login_mode_auto_login and account.account_info.account.endswith("\n"):
            return f"第 {idx} 个账号 {account.name} 配置为账号密码登录，但QQ号末尾有多余换行符，请重新输入QQ，不要输入额外字符，如换行符。"
        if account.name in name_to_index:
            return f"第{idx}个账号的名称 {account.name} 与第{name_to_index[account.name]}个账号的名称重复，请调整为不同的名字"
        name_to_index[account.name] = idx

        dhi = account.dnf_helper_info
        if dhi.userId != "":
            try:
                int(dhi.userId)
            except (ValueError, TypeError):
                return (
                    f"第{idx}个账号配置的dnf助手信息的社区ID(userId)=[{dhi.userId}]似乎为昵称，"
                    f"请仔细检查是否与昵称(nickName)=[{dhi.nickName}]的值填反了？"
                    "id应该类似[504051073]，而昵称则形如[风之凌殇]"
                )
    return ""


def _account_to_raw(acc) -> dict:
    from data_struct import to_raw_type

    raw = json.loads(json.dumps(to_raw_type(acc)))
    for attr in _DYNAMIC_ACCOUNT_ATTRS:
        raw.pop(attr, None)
    return raw


def _config_to_raw(cfg) -> dict:
    from data_struct import to_raw_type

    raw = json.loads(json.dumps(to_raw_type(cfg)))
    common = raw.get("common")
    if isinstance(common, dict):
        for attr in _DYNAMIC_COMMON_ATTRS:
            common.pop(attr, None)
    for acc_raw in raw.get("account_configs") or []:
        if isinstance(acc_raw, dict):
            for attr in _DYNAMIC_ACCOUNT_ATTRS:
                acc_raw.pop(attr, None)
    return raw


def _load_normalized_config_from_file():
    return _normalize_config(_read_config_raw())


def _collect_qq_accounts(cfg) -> list[str]:
    """收集已启用且能确定 QQ 的账号（对齐 PC cfg.get_qq_accounts，并兼容移动端登录态缓存与未登录账号）。"""
    from util import is_valid_qq, uin2qq

    result: list[str] = []
    for acc in cfg.account_configs:
        if not acc.enable:
            continue
        ai = acc.account_info
        qq = ""
        if ai.has_login():
            try:
                qq = uin2qq(ai.uin)
            except Exception:
                qq = ""
        if not qq:
            cache_file = os.path.join(".cached", f".saved_skey.{acc.name}.json")
            if os.path.isfile(cache_file):
                try:
                    with open(cache_file, encoding="utf-8") as f:
                        cached = json.load(f)
                    uin = str(cached.get("uin") or "")
                    if uin:
                        qq = uin2qq(uin)
                except Exception:
                    qq = ""
        if not qq and ai.has_set_account() and is_valid_qq(str(ai.account)):
            qq = str(ai.account)
        if qq and qq not in result:
            result.append(qq)
    return result


def _refresh_global_config_if_idle() -> None:
    import config as config_mod

    with _STATE_LOCK:
        running = bool(_STATE["running"])
    if not running:
        config_mod.load_config(reset_before_load=True)
    elif not config_mod.g_config.loaded:
        config_mod.load_config(reset_before_load=True)


def cmd_config_get(params: dict) -> dict:
    cfg = _load_normalized_config_from_file()
    _apply_display_defaults(cfg, save_mode=False)
    return _config_to_raw(cfg)


def cmd_config_save(params: dict) -> dict:
    with _STATE_LOCK:
        running = bool(_STATE["running"])
    if running:
        raise RuntimeError("任务运行中，禁止保存配置")

    raw = params.get("raw")
    if not isinstance(raw, dict):
        raise ValueError("config.save 需要 raw dict")

    existing = _read_config_raw()
    merged = _deep_merge(existing, raw)
    cfg = _normalize_config(merged)

    err = _config_check_error(cfg)
    if err:
        raise ValueError(err)

    _apply_display_defaults(cfg, save_mode=True)
    out_raw = _config_to_raw(cfg)
    try:
        text = toml.dumps(out_raw)
    except Exception as e:  # noqa: BLE001
        raise ValueError(f"配置无法序列化为 TOML: {e}") from e

    _atomic_write_text(_config_path(), text)

    import config as config_mod

    config_mod.load_config(reset_before_load=True)
    return {"ok": True}


def cmd_config_new_account(params: dict) -> dict:
    import config as config_mod

    existing_raw = _read_config_raw()
    existing_accounts = existing_raw.get("account_configs") if isinstance(existing_raw, dict) else []
    if not isinstance(existing_accounts, list):
        existing_accounts = []
    name = params.get("name")
    if name is None or str(name) == "":
        name = f"默认账号名-{len(existing_accounts) + 1}"
    acc = config_mod.AccountConfig()
    acc.name = str(name)
    acc.auto_update_config({})
    _apply_display_defaults_to_account(acc, save_mode=False)
    return {"account": _account_to_raw(acc)}


def cmd_config_import_from_qr(params: dict) -> dict:
    """导入电脑配置工具生成的二维码内容：支持直接 payload 与 djcconfig:// 局域网临时服务。"""
    import config_qr

    with _STATE_LOCK:
        running = bool(_STATE["running"])
    if running:
        raise RuntimeError("任务运行中，禁止导入配置")

    text = str(params.get("text") or "").strip()
    if not text:
        raise ValueError("二维码内容为空")

    payload_text = text
    if text.startswith("djcconfig://"):
        from urllib.parse import urlparse

        parsed = urlparse(text)
        host = parsed.hostname or ""
        port = parsed.port
        if not host or not port:
            raise ValueError("无效的配置二维码链接")
        fetch_url = f"http://{host}:{port}{parsed.path or '/'}"
        try:
            import requests

            resp = requests.get(fetch_url, timeout=15)
            if resp.status_code != 200:
                raise RuntimeError(f"HTTP {resp.status_code}")
            payload_text = resp.text.strip()
        except Exception as e:  # noqa: BLE001
            raise RuntimeError(f"从电脑拉取配置失败，请确认手机与电脑在同一局域网且二维码窗口未关闭: {e}") from e
    elif text.startswith("http://") or text.startswith("https://"):
        try:
            import requests

            resp = requests.get(text, timeout=15)
            if resp.status_code != 200:
                raise RuntimeError(f"HTTP {resp.status_code}")
            payload_text = resp.text.strip()
        except Exception as e:  # noqa: BLE001
            raise RuntimeError(f"从链接拉取配置失败: {e}") from e

    minimal = config_qr.decode_payload(payload_text)
    merged = config_qr.merge_minimal_into_default(minimal)
    cfg = _normalize_config(merged)
    err = _config_check_error(cfg)
    if err:
        raise ValueError(f"导入配置校验失败: {err}")
    _apply_display_defaults(cfg, save_mode=True)
    out_raw = _config_to_raw(cfg)
    try:
        text_content = toml.dumps(out_raw)
    except Exception as e:  # noqa: BLE001
        raise ValueError(f"导入配置无法序列化为 TOML: {e}") from e
    _atomic_write_text(_config_path(), text_content)

    import config as config_mod

    config_mod.load_config(reset_before_load=True)
    return {
        "ok": True,
        "account_count": len(cfg.account_configs),
        "account_names": [acc.name for acc in cfg.account_configs],
    }


def cmd_config_meta(params: dict) -> dict:
    import game_info
    from config_cloud import config_cloud
    from setting import dnf_area_server_list_config
    from version import now_version, ver_time

    servers = []
    for area in dnf_area_server_list_config():
        for server in area.opt_data_array:
            servers.append(
                {
                    "id": server.v,
                    "name": server.t,
                    "area_id": area.v,
                    "area_name": area.t,
                }
            )

    mobile_games = ["无", "任意手游", *sorted(game_info.get_name_2_mobile_game_info_map().keys())]

    cloud = config_cloud()
    return {
        "version": now_version,
        "ver_time": ver_time,
        "defaultAccount": "123456789",
        "defaultUin": "o123456789",
        "arkLotteryActId": 10018,
        "servers": servers,
        "mobileGames": mobile_games,
        "accountLoginModes": [
            {"value": "qr_login", "label": "扫码/点击头像登录"},
            {"value": "auto_login", "label": "账号密码自动登录"},
        ],
        "qqLoginModes": [
            {"value": "normal", "label": "普通", "supported": True},
            {"value": "xinyue", "label": "心悦", "supported": True},
            {"value": "qzone", "label": "QQ空间", "supported": True},
            {"value": "club_vip", "label": "club.vip", "supported": True},
            {"value": "iwan", "label": "爱玩", "supported": True},
            {"value": "jinggai", "label": "井盖杯", "supported": True},
            {"value": "djc", "label": "道聚城", "supported": True},
            {"value": "supercore", "label": "超享玩", "supported": True},
            {"value": "guanjia", "label": "安全管家", "supported": False},
            {"value": "wegame", "label": "Wegame", "supported": False},
        ],
        "externalLinks": dict(_EXTERNAL_LINKS),
        "pay": {
            "items": list(PAY_ITEM_NAMES),
            "itemMoney": dict(PAY_ITEM_MONEY_MAP),
            "types": list(PAY_TYPE_NAMES),
            "typeValues": dict(PAY_TYPE_NAME_TO_TYPE),
            "maintainingTypes": list(cloud.maintaining_payment_name_list),
            "enableCardSecret": bool(cloud.enable_card_secret),
            "enablePayDirectly": bool(cloud.enable_pay_directly),
            "showCardSecretFirst": bool(cloud.show_card_secret_first),
            "enableAlipayRedpacket": bool(cloud.enable_alipay_redpacket),
            "enableRecommendReward": bool(cloud.enable_recommend_reward),
            "autoUpdaterDlcPurchaseUrl": cloud.auto_updater_dlc_purchase_url,
            "payByMonthPurchaseUrl": cloud.pay_by_month_purchase_url,
        },
    }


def cmd_config_query_roles(params: dict) -> dict:
    """查询指定账号在指定区服的 DNF 角色列表（对齐 PC RoleSelector / CheckSkeyThread）。"""
    import config as config_mod
    import djc_helper

    cfg = _load_normalized_config_from_file()
    raw_account = params.get("account")
    if isinstance(raw_account, dict):
        acc = config_mod.AccountConfig()
        acc.auto_update_config(raw_account)
    else:
        idx = params.get("accountIndex")
        if idx is None:
            raise ValueError("config.queryRoles 需要 account 或 accountIndex")
        idx = int(idx)
        if not (0 <= idx < len(cfg.account_configs)):
            raise ValueError(f"账号下标 {idx} 越界（共 {len(cfg.account_configs)}）")
        acc = cfg.account_configs[idx]

    server_id = str(params.get("serverId") or "").strip()
    if not server_id:
        raise ValueError("请先选择服务器")

    if acc.login_mode == acc.login_mode_by_hand:
        acc.login_mode = acc.login_mode_qr_login

    helper = djc_helper.DjcHelper(acc, cfg.common)
    if not (acc.account_info.has_login() and acc.account_info.skey):
        ok, msg = _ensure_login(acc, cfg.common)
        if not ok:
            raise RuntimeError(msg)
        # _ensure_login 内部已把 skey 写入 acc.account_info
        helper = djc_helper.DjcHelper(acc, cfg.common)

    try:
        helper.fetch_pskey()
        helper.check_skey_expired()
        roles = helper.query_dnf_rolelist(server_id, need_print=False)
    except Exception as e:  # noqa: BLE001
        raise RuntimeError(f"查询角色列表失败: {e}") from e

    return {
        "ok": True,
        "serverId": server_id,
        "roles": [
            {
                "roleid": role.roleid,
                "rolename": role.rolename,
                "forceid": role.forceid,
                "level": role.level,
                "force_name": role.get_force_name(),
            }
            for role in roles
        ],
    }


def cmd_config_parse_dnf_helper_url(params: dict) -> dict:
    from util import parse_url_param

    url = str(params.get("url") or "")
    return {
        "userId": parse_url_param(url, "userId").strip(),
        "nickname": parse_url_param(url, "nickname").strip(),
        "token": parse_url_param(url, "token").strip(),
        "uniqueRoleId": parse_url_param(url, "uniqueRoleId").strip(),
    }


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
        # 不支持 by_hand，自动迁移为 qr_login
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
    import djc_helper

    # 每账号独立副本，避免并发修改共享的配置对象
    acc = copy.deepcopy(account)
    common = copy.deepcopy(common_cfg)
    buy = copy.deepcopy(buy_info)
    out = {"account": acc.name, "ok": True, "activities": [], "stopped": False}

    helper = djc_helper.DjcHelper(acc, common, buy)
    acts = helper.get_activity_funcs_to_run(buy)
    call("runtime.log", {"level": "INFO", "text": f"[{acc.name}] 待运行活动 {len(acts)} 个"}, timeout=30)
    for act_name, act_func in acts:
        if _STOP_EVENT.is_set():
            out["stopped"] = True
            call("runtime.log", {"level": "WARN", "text": f"[{acc.name}] 收到停止请求，跳过剩余活动"}, timeout=30)
            break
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
        if _STOP_EVENT.is_set():
            results.append({"account": account.name, "ok": False, "error": "已停止", "activities": []})
            continue
        ok, msg = _ensure_login(account, cfg.common)
        call("runtime.log", {"level": "INFO" if ok else "WARN", "text": f"[{account.name}] {msg}"}, timeout=15)
        if ok:
            ready_accounts.append(account)
        else:
            results.append({"account": account.name, "ok": False, "error": msg, "activities": []})
    if not ready_accounts:
        if _STOP_EVENT.is_set():
            return {"ok": False, "message": "已停止", "accounts": results}
        return {"ok": False, "message": "所有账号均未完成登录", "accounts": results}
    if _STOP_EVENT.is_set():
        return {"ok": False, "message": "已停止", "accounts": results}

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
    if (
        getattr(cfg.common, "try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once", False)
        and not _STOP_EVENT.is_set()
    ):
        try:
            from main_def import try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once

            try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once(cfg, buy_info)
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"全部账号运行后再次领取编年史奖励失败: {e}")
    return {
        "ok": True,
        "account_count": len(ready_accounts),
        "ok_accounts": ok_accounts,
        "stopped": _STOP_EVENT.is_set(),
        "accounts": results,
    }


def cmd_runtime_start(params: dict) -> dict:
    with _STATE_LOCK:
        if _STATE["running"]:
            return {"ok": False, "message": "已有任务在运行"}
        _STATE["running"] = True
        _STATE["stopping"] = False
        _STATE["error"] = ""
    _STOP_EVENT.clear()
    try:
        import qq_login as mobile_qq

        mobile_qq.set_stop_check(_STOP_EVENT.is_set)
    except Exception:  # noqa: BLE001
        pass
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
            _STATE["stopping"] = False


def cmd_runtime_stop(params: dict) -> dict:
    _STOP_EVENT.set()
    with _STATE_LOCK:
        running = bool(_STATE["running"])
        if running:
            _STATE["stopping"] = True
    try:
        call("runtime.log", {"level": "WARN", "text": "收到停止请求，将在当前活动结束后停止"}, timeout=10)
    except Exception:
        pass
    return {"ok": True, "running": running, "stopping": _STOP_EVENT.is_set()}


def cmd_login_clear_status(params: dict) -> dict:
    import util

    util.clear_login_status()
    return {
        "ok": True,
        "message": (
            "登录状态已经清除完毕，可使用新账号重新运行~\n"
            "\n"
            "友情提示：清除登录状态是否是为了登录另外一个qq来领取奖励？\n"
            "如果是这样，推荐使用小助手已有的多账号配置功能，可实现领取多个账号的需求~"
        ),
    }


def cmd_notice_list(params: dict) -> dict:
    from notice import NoticeManager

    manager = NoticeManager(download_only_if_not_exists=True)
    manager.file_name = manager.archived_notices_file_name
    manager.load(download_only_if_not_exists=True)
    notices = sorted(manager.notices, key=lambda notice: notice.send_at, reverse=True)
    return {
        "ok": True,
        "notices": [
            {
                "title": notice.title,
                "message": notice.message,
                "send_at": notice.send_at,
                "open_url": notice.open_url,
                "sender": notice.sender,
                "show_type": notice.show_type,
            }
            for notice in notices
        ],
    }


def cmd_update_check(params: dict) -> dict:
    import config as config_mod
    import update as update_mod
    from version import now_version, ver_time

    _refresh_global_config_if_idle()
    cfg = config_mod.config()

    source = "github"
    try:
        ui = update_mod.get_update_info(cfg.common)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"从 GitHub 获取更新信息失败，尝试从 Gitee 获取版本号: {e}")
        try:
            version_list = update_mod.get_version_list_from_gitee()
            if not version_list:
                raise RuntimeError("Gitee 版本列表为空")
            latest_version = version_list[0]
        except Exception as gitee_err:  # noqa: BLE001
            raise RuntimeError(f"检查更新失败，无法获取更新信息: {gitee_err}") from gitee_err
        source = "gitee"
        ui = update_mod.UpdateInfo()
        ui.latest_version = latest_version
        ui.netdisk_link = cfg.common.netdisk_link
        ui.netdisk_passcode = "fzls"
        ui.update_message = (
            "当前无法访问github，暂时无法获取更新内容，若欲知更新内容，请浏览gitee主页进行查看哦~\n\n"
            "https://gitee.com/fzls/djc_helper/blob/master/CHANGELOG.MD"
        )

    result = {
        "ok": True,
        "current_version": now_version,
        "ver_time": ver_time,
        "latest_version": ui.latest_version,
        "need_update": bool(update_mod.need_update(now_version, ui.latest_version)),
        "update_message": ui.update_message,
        "netdisk_link": ui.netdisk_link,
        "netdisk_passcode": ui.netdisk_passcode,
        "source": source,
    }

    if params.get("withDlc", True):
        qq_accounts = _collect_qq_accounts(cfg)
        try:
            from main_def import has_buy_auto_updater_dlc

            result["has_dlc"] = bool(has_buy_auto_updater_dlc(qq_accounts))
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"查询自动更新DLC权限失败: {e}")
            result["has_dlc"] = False
            result["dlc_check_error"] = str(e)
    return result


def cmd_update_auto_check(params: dict) -> dict:
    """App 内自动更新检查：需开启自动更新与对应时机的检查开关、且已购买自动更新DLC时才返回需要下载。"""
    import config as config_mod

    _refresh_global_config_if_idle()
    cfg = config_mod.config()
    trigger = str(params.get("trigger") or "start")
    common = cfg.common
    if not bool(getattr(common, "auto_update_on_start", True)):
        return {"ok": True, "should_download": False, "skipped": True, "reason": "auto_update_disabled"}
    check_flag = bool(common.check_update_on_start) if trigger == "start" else bool(common.check_update_on_end)
    if not check_flag:
        return {"ok": True, "should_download": False, "skipped": True, "reason": "check_disabled"}

    qq_accounts = _collect_qq_accounts(cfg)
    if not qq_accounts:
        return {"ok": True, "should_download": False, "skipped": True, "reason": "no_accounts"}
    try:
        from main_def import has_buy_auto_updater_dlc

        has_dlc = bool(has_buy_auto_updater_dlc(qq_accounts))
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"自动更新：查询DLC权限失败: {e}")
        return {"ok": True, "should_download": False, "error": str(e)}
    if not has_dlc:
        return {"ok": True, "should_download": False, "skipped": True, "reason": "no_dlc"}

    try:
        check_res = cmd_update_check({"withDlc": False})
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"自动更新：检查更新失败: {e}")
        return {"ok": True, "should_download": False, "error": str(e)}

    need_update = bool(check_res.get("need_update")) and bool(check_res.get("latest_version"))
    if need_update:
        _bridge_log(
            "INFO",
            f"自动更新：当前版本 v{check_res.get('current_version')}，发现新版本 v{check_res.get('latest_version')}",
        )
    return {
        "ok": True,
        "should_download": need_update,
        "need_update": need_update,
        "has_dlc": True,
        "latest_version": check_res.get("latest_version", ""),
        "current_version": check_res.get("current_version", ""),
    }


def cmd_update_download_apk(params: dict) -> dict:
    from config_cloud import config_cloud

    latest_version = str(params.get("latestVersion") or "").strip()
    if not latest_version:
        raise ValueError("缺少 latestVersion")
    download_dir = str(params.get("downloadDir") or "").strip()
    if not download_dir:
        raise ValueError("缺少 downloadDir")
    os.makedirs(download_dir, exist_ok=True)

    def download_by_alist() -> str:
        from alist import download_from_alist

        remote_name = ANDROID_APK_ALIST_NAME_TEMPLATE.format(version=latest_version)
        local_name = f"djc_helper_mobile_v{latest_version}.apk"
        return download_from_alist(f"/{remote_name}", download_dir, filename=local_name)

    def download_by_github() -> str:
        from download import download_latest_github_release

        return download_latest_github_release(
            download_dir=download_dir,
            asset_name=ANDROID_APK_GITHUB_ASSET_NAME,
            version=latest_version,
        )

    prefer_alist = bool(config_cloud().dlc_prefer_alist)
    order = [("alist", download_by_alist), ("github", download_by_github)]
    if not prefer_alist:
        order = [("github", download_by_github), ("alist", download_by_alist)]

    errors: list[str] = []
    for source_name, download_func in order:
        try:
            _bridge_log("INFO", f"开始从 {source_name} 下载新版本 APK...")
            filepath = download_func()
            if filepath and os.path.isfile(filepath) and os.path.getsize(filepath) > 0:
                return {
                    "ok": True,
                    "source": source_name,
                    "version": latest_version,
                    "filepath": os.path.abspath(filepath),
                    "size": os.path.getsize(filepath),
                }
            errors.append(f"{source_name} 未返回有效安装包")
        except Exception as e:  # noqa: BLE001
            errors.append(f"{source_name}: {e}")
            _bridge_log("WARN", f"从 {source_name} 下载 APK 失败: {e}")

    raise RuntimeError("下载新版本 APK 失败：" + "；".join(errors))


def _parse_game_qqs(value) -> list[str]:
    if value is None:
        return []
    if isinstance(value, (list, tuple)):
        return [str(item).strip() for item in value if str(item).strip()]
    text = str(value).strip(" ,")
    if text == "":
        return []
    return [part.strip() for part in text.split(",")]


def _check_qqs(qq: str, game_qqs: list[str], recommender_qq: str) -> str:
    from util import is_valid_qq

    for qq_to_check in [qq, *game_qqs]:
        if not is_valid_qq(qq_to_check):
            return f"无效的QQ：{qq_to_check}"

    if len(game_qqs) > 5:
        return "最多五个QQ哦，如果有更多QQ，建议用配置工具添加多个账号一起使用（任意一个有权限就可以），无需全部填写~"

    if recommender_qq != "":
        if not is_valid_qq(recommender_qq):
            return f"推荐人QQ不是有效的QQ：{recommender_qq}"
        if recommender_qq == qq:
            return f"推荐人QQ不能与当前主QQ一样：{recommender_qq}"

    return CHECK_RESULT_OK


def _pay_server_check() -> dict:
    import requests

    from server import get_pay_server_addr
    from version import now_version, ver_time

    server_not_online_message = (
        "无法访问服务器，若非最新版本，请尝试更新小助手版本~ 保底可使用扫码付费后私聊的方式购买，具体流程请参考【付费指引/付费指引.docx】\n\n"
        f"当前使用版本为： v{now_version} {ver_time}"
    )
    try:
        res = requests.get(get_pay_server_addr(), timeout=3)
        if res.status_code == 200:
            return {"ok": True}
        if res.status_code == 403:
            return {"ok": False, "code": 403, "title": "请求过快", "message": "请不要频繁点击按钮，小水管撑不住的<_<"}
        return {
            "ok": False,
            "code": res.status_code,
            "title": "出错了",
            "message": server_not_online_message,
        }
    except Exception:  # noqa: BLE001
        return {"ok": False, "code": 0, "title": "出错了", "message": server_not_online_message}


def _check_pay_type_name(pay_type_name: str) -> str:
    from config_cloud import config_cloud

    cfg = config_cloud()
    if pay_type_name in cfg.maintaining_payment_name_list:
        other_pay_type_list = [t for t in PAY_TYPE_NAMES if t not in cfg.maintaining_payment_name_list]
        other_pay_type_tip = "或者".join(other_pay_type_list)
        return (
            f"支付网站的 {pay_type_name} 渠道暂时在维护中，请选择 {other_pay_type_tip} 进行支付\n"
            "\n"
            f"若卡密网站的 {pay_type_name} 渠道可用，可以在那边下单后再使用卡密~"
        )
    return ""


def _reset_pay_caches() -> None:
    try:
        from util import cache_name_download, cache_name_user_buy_info, reset_cache

        reset_cache(cache_name_download)
        reset_cache(cache_name_user_buy_info)
    except Exception:
        pass


def cmd_pay_server_check(params: dict) -> dict:
    return _pay_server_check()


def cmd_pay_buy_by_card(params: dict) -> dict:
    import requests

    from server import get_pay_server_addr

    card = str(params.get("card") or "").strip()
    secret = str(params.get("secret") or "").strip()
    qq = str(params.get("qq") or "").strip()
    game_qqs = _parse_game_qqs(params.get("gameQqs", params.get("game_qqs")))
    recommender_qq = str(params.get("recommenderQq", params.get("recommender_qq")) or "").strip()

    if len(card.split("-")) != 3:
        return {"ok": False, "title": "出错了", "message": "无效的卡号"}
    if len(secret) != 32:
        return {"ok": False, "title": "出错了", "message": "无效的卡密"}
    msg = _check_qqs(qq, game_qqs, recommender_qq)
    if msg != CHECK_RESULT_OK:
        return {"ok": False, "title": "出错了", "message": msg}

    server_check = _pay_server_check()
    if not server_check.get("ok"):
        return server_check

    req_body = {
        "card_secret": {"card": card, "secret": secret},
        "qq": qq,
        "game_qqs": game_qqs,
        "recommender_qq": recommender_qq,
    }
    server_addr = get_pay_server_addr()
    try:
        raw_res = requests.post(f"{server_addr}/pay", json=req_body, timeout=20)
    except Exception as e:  # noqa: BLE001
        _reset_pay_caches()
        return {
            "ok": False,
            "title": "出错了",
            "message": f"请求出现异常，报错如下:\n\n{e}\n\n可以试试使用付款方式二进行付款~\n",
        }
    _reset_pay_caches()

    try:
        from network import process_result

        process_result("使用卡密", raw_res)
    except Exception:
        pass

    if raw_res.status_code != 200:
        return {
            "ok": False,
            "title": "出错了",
            "message": f"服务器似乎暂时挂掉了, 请稍后再试试, result={raw_res.text}",
        }

    try:
        data = raw_res.json()
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "title": "出错了", "message": f"解析服务器返回失败: {e}"}
    res_msg = data.get("msg", PAY_RESULT_OK) if isinstance(data, dict) else PAY_RESULT_OK

    if res_msg == PAY_RESULT_OK:
        message = (
            "卡密使用成功，目前有缓存机制，因此可能不会立即生效。一般会在15分钟生效，请耐心等候。"
            "如果30分钟后仍未生效，可以去QQ群联系我进行反馈~"
        )
        extra_message = ""
        if card.startswith("auto_update"):
            extra_message = "自动更新已激活，下次启动小助手时将自动生效，具体操作流程请看【付费指引/付费指引.docx】"
        return {"ok": True, "title": "处理成功", "message": message, "extra_message": extra_message}
    return {"ok": False, "title": "使用失败", "message": str(res_msg)}


def cmd_pay_submit_order(params: dict) -> dict:
    import requests

    from server import get_pay_server_addr

    qq = str(params.get("qq") or "").strip()
    game_qqs = _parse_game_qqs(params.get("gameQqs", params.get("game_qqs")))
    recommender_qq = str(params.get("recommenderQq", params.get("recommender_qq")) or "").strip()
    item_name = str(params.get("itemName", params.get("item_name")) or "").strip()
    pay_type_name = str(params.get("payTypeName", params.get("pay_type_name")) or "").strip()

    if item_name not in PAY_ITEM_MONEY_MAP:
        return {"ok": False, "title": "出错了", "message": f"无效的付费内容：{item_name}"}
    if pay_type_name not in PAY_TYPE_NAME_TO_TYPE:
        return {"ok": False, "title": "出错了", "message": f"无效的付款方式：{pay_type_name}"}

    maintain_msg = _check_pay_type_name(pay_type_name)
    if maintain_msg:
        return {"ok": False, "title": "提示", "message": maintain_msg}

    msg = _check_qqs(qq, game_qqs, recommender_qq)
    if msg != CHECK_RESULT_OK:
        return {"ok": False, "title": "出错了", "message": msg}

    server_check = _pay_server_check()
    if not server_check.get("ok"):
        return server_check

    pay_type = PAY_TYPE_NAME_TO_TYPE[pay_type_name]
    req_body = {
        "qq": qq,
        "game_qqs": game_qqs,
        "recommender_qq": recommender_qq,
        "pay_type": pay_type,
        "item_name": item_name,
    }
    server_addr = get_pay_server_addr()
    try:
        raw_res = requests.post(f"{server_addr}/submit_order", json=req_body, timeout=20)
    except Exception as e:  # noqa: BLE001
        _reset_pay_caches()
        return {
            "ok": False,
            "title": "出错了",
            "message": f"直接购买出现异常，报错如下:\n\n{e}\n\n可以尝试卡密方案付款或者使用付款方式二直接付款\n",
        }
    _reset_pay_caches()

    try:
        from network import process_result

        process_result("直接购买", raw_res)
    except Exception:
        pass

    if raw_res.status_code != 200:
        return {
            "ok": False,
            "title": "出错了",
            "message": f"服务器似乎暂时挂掉了, 请稍后再试试, result={raw_res.text}",
        }

    try:
        data = raw_res.json()
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "title": "出错了", "message": f"解析服务器返回失败: {e}"}
    res_msg = data.get("msg", PAY_RESULT_OK) if isinstance(data, dict) else PAY_RESULT_OK
    order_url = str(data.get("order_url", "")) if isinstance(data, dict) else ""

    if res_msg == PAY_RESULT_OK:
        return {"ok": True, "title": "处理成功", "message": "下单成功，即将打开支付页面", "order_url": order_url}
    return {"ok": False, "title": "使用失败", "message": str(res_msg)}


def cmd_pay_purchase_url(params: dict) -> dict:
    from config_cloud import config_cloud

    kind = str(params.get("kind") or "").strip()
    server_check = _pay_server_check()
    if not server_check.get("ok"):
        return server_check

    cfg = config_cloud()
    if kind == "dlc":
        return {"ok": True, "url": cfg.auto_updater_dlc_purchase_url}
    if kind == "month":
        return {"ok": True, "url": cfg.pay_by_month_purchase_url}
    raise ValueError(f"未知购买类型: {kind}")


def cmd_pay_buy_info(params: dict) -> dict:
    from main_def import get_user_buy_info, has_buy_auto_updater_dlc

    cfg = _load_normalized_config_from_file()
    qq_accounts = _collect_qq_accounts(cfg)

    try:
        _bridge_log("INFO", "2/3 开始尝试获取自动更新DLC的信息")
        has_dlc = has_buy_auto_updater_dlc(qq_accounts)
        _bridge_log("INFO", "3/3 开始尝试获取按月付费的信息")
        user_buy_info = get_user_buy_info(qq_accounts)
    except Exception as e:  # noqa: BLE001
        raise RuntimeError(f"查询付费信息失败: {e}") from e

    dlc_info = "注意：自动更新和按月付费是两个完全不同的东西，具体区别请看 付费指引/付费指引.docx\n"
    if has_dlc:
        dlc_info += (
            "已购买自动更新DLC"
            "\n\t请注意这里的两月是指从2.8开始累积未付费时长最多允许为两个月，是给2.8以前购买DLC的朋友的小福利"
            "\n\t如果4.11以后才购买就享受不到这个的，因为购买时自2.8开始的累积未付费时长已经超过两个月"
        )
    else:
        dlc_info += "当前所有账号均未购买自动更新DLC"
    monthly_pay_info = user_buy_info.description()

    return {
        "ok": True,
        "qq_account_count": len(qq_accounts),
        "has_dlc": bool(has_dlc),
        "dlc_info": dlc_info,
        "monthly_pay_info": monthly_pay_info,
    }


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
    user_agent = str(params.get("user_agent") or "")
    browser = MobileBrowser(user_agent=user_agent)
    info: dict = {"requested_url": url}
    try:
        browser.open(url, user_agent=user_agent)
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
    ql.TRY_ONE_KEY = bool(params.get("one_key", False))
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
            "common_openid_len": len(lr.common_openid or ""),
            "common_access_token_len": len(lr.common_access_token or ""),
            "xinyue_openid_len": len(lr.xinyue_openid or ""),
            "xinyue_access_token_len": len(lr.xinyue_access_token or ""),
            "iwan_openid_len": len(lr.iwan_openid or ""),
            "iwan_access_token_len": len(lr.iwan_access_token or ""),
            "access_token_len": len(lr.common_access_token or ""),
            "vuserid_set": bool(lr.vuserid),
        }
        return {
            "ok": bool(lr.skey),
            "account": acc.name,
            "login_mode": login_mode,
            "pt_mode": pt_mode,
            "summary": summary,
        }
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
    user_agent = str(params.get("user_agent") or "")
    browser = MobileBrowser(user_agent=user_agent)
    out: dict = {"name": params.get("name", "")}
    try:
        if params.get("clear", True):
            browser.clear_cookies()
        if url:
            browser.open(url, user_agent=user_agent)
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


def cmd_debug_cookies(params: dict) -> dict:
    """调试用：读取指定 URL 在 WebView CookieManager 中的 Cookie 名/域名/长度（不返回明文）。"""
    from .browser import MobileBrowser

    url = str(params.get("url") or "")
    browser = MobileBrowser()
    try:
        cookies = browser.get_cookies(url)
        return {
            "ok": True,
            "url": url,
            "cookies": [
                {"name": c.get("name", ""), "domain": c.get("domain", ""), "len": len(c.get("value", ""))}
                for c in cookies
            ],
        }
    finally:
        try:
            browser.quit()
        except Exception:
            pass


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


def cmd_debug_install_apk(params: dict) -> dict:
    """调试用：对指定 APK 路径走一次 FileProvider 拉起系统安装器（验证自动更新安装链路）。"""
    filepath = str(params.get("filepath") or "").strip()
    if not filepath:
        raise ValueError("缺少 filepath")
    ok = bool(call("native.installApk", {"filepath": filepath}, timeout=30))
    return {"ok": ok, "filepath": filepath}


def register_handlers() -> None:
    bridge = get_bridge()
    bridge.register("config.get", cmd_config_get)
    bridge.register("config.save", cmd_config_save)
    bridge.register("config.switches", cmd_config_switches)
    bridge.register("config.meta", cmd_config_meta)
    bridge.register("config.newAccount", cmd_config_new_account)
    bridge.register("config.importFromQr", cmd_config_import_from_qr)
    bridge.register("config.queryRoles", cmd_config_query_roles)
    bridge.register("config.parseDnfHelperUrl", cmd_config_parse_dnf_helper_url)
    bridge.register("login.clearStatus", cmd_login_clear_status)
    bridge.register("notice.list", cmd_notice_list)
    bridge.register("update.check", cmd_update_check)
    bridge.register("update.autoCheck", cmd_update_auto_check)
    bridge.register("update.downloadApk", cmd_update_download_apk)
    bridge.register("pay.serverCheck", cmd_pay_server_check)
    bridge.register("pay.buyByCard", cmd_pay_buy_by_card)
    bridge.register("pay.submitOrder", cmd_pay_submit_order)
    bridge.register("pay.purchaseUrl", cmd_pay_purchase_url)
    bridge.register("pay.buyInfo", cmd_pay_buy_info)
    bridge.register("runtime.start", cmd_runtime_start)
    bridge.register("runtime.stop", cmd_runtime_stop)
    bridge.register("runtime.status", cmd_runtime_status)
    bridge.register("debug.djcProbe", cmd_debug_djc_probe)
    bridge.register("debug.pageProbe", cmd_debug_page_probe)
    bridge.register("debug.runJs", cmd_debug_run_js)
    bridge.register("debug.login", cmd_debug_login)
    bridge.register("debug.cookies", cmd_debug_cookies)
    bridge.register("debug.hint", cmd_debug_hint)
    bridge.register("debug.installApk", cmd_debug_install_apk)


def run_forever() -> None:
    bridge = get_bridge()
    register_handlers()
    port = bridge.start_command_server()
    bridge.notify_ready(port)
    call("runtime.log", {"level": "INFO", "text": f"Python 运行时就绪，命令端口 {port}"}, timeout=10)
    bridge.wait_forever()

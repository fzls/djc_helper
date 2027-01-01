"""移动端运行编排与 dart/HTTP 桥接命令处理。"""

from __future__ import annotations

import copy
import datetime
import json
import os
import shutil
import threading
from concurrent.futures import ThreadPoolExecutor, as_completed

import toml

from .bridge import call, get_bridge
from .platform import _atomic_write_text

_STATE = {"running": False, "last_result": None, "error": "", "stopping": False}
_STATE_LOCK = threading.Lock()
_STOP_EVENT = threading.Event()
_RUN_PROGRESS_LOCK = threading.Lock()
_RUN_PROGRESS_STATE = {"total": 0, "index_by_name": {}, "done": 0, "ok": 0}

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


def _emit_run_progress(**payload) -> None:
    """把运行进度推给 Flutter 宿主，用于刷新运行中通知/实时通知（超级岛）与进度条。"""
    try:
        call("runtime.progress", payload, timeout=5)
    except Exception:
        pass


def _run_progress_reset(ready_accounts) -> None:
    with _RUN_PROGRESS_LOCK:
        _RUN_PROGRESS_STATE["total"] = len(ready_accounts)
        _RUN_PROGRESS_STATE["index_by_name"] = {a.name: i for i, a in enumerate(ready_accounts, start=1)}
        _RUN_PROGRESS_STATE["done"] = 0
        _RUN_PROGRESS_STATE["ok"] = 0


def _has_saved_login(account) -> bool:
    cache_file = os.path.join(".cached", f".saved_skey.{account.name}.json")
    if not os.path.isfile(cache_file):
        return False
    try:
        with open(cache_file, encoding="utf-8") as f:
            cached = json.load(f)
        return bool(str(cached.get("uin") or "") and str(cached.get("skey") or ""))
    except Exception:
        return False


def _is_runnable_account(a) -> bool:
    """启用（含安全模式/运行环境过滤）且已登录/有登录缓存，或可走扫码/账密登录流程。"""
    if not a.is_enabled():
        return False
    ai = a.account_info
    if ai.has_login() or _has_saved_login(a):
        return True
    if a.login_mode == a.login_mode_qr_login:
        # 对齐 PC：未缓存登录态时仍可进入登录流程（扫码 / 点击头像 / 一键授权）
        return True
    return a.login_mode == a.login_mode_auto_login and bool(ai.account and ai.password)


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

    _backup_config_before_save()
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
    # 覆盖前先备份当前配置，避免误导入后无法恢复
    _backup_config_before_save()
    _atomic_write_text(_config_path(), text_content)

    import config as config_mod

    config_mod.load_config(reset_before_load=True)
    return {
        "ok": True,
        "account_count": len(cfg.account_configs),
        "account_names": [acc.name for acc in cfg.account_configs],
    }


_APP_RANDOM_FACE = ""


def cmd_config_meta(params: dict) -> dict:
    global _APP_RANDOM_FACE
    import game_info
    import util
    from config_cloud import config_cloud
    from setting import dnf_area_server_list_config
    from version import now_version, ver_time

    if not _APP_RANDOM_FACE:
        _APP_RANDOM_FACE = util.get_random_face()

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
        "author": "风之凌殇",
        "randomFace": _APP_RANDOM_FACE,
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
    """确保账号有可用登录态，并执行 PC 启动预检（pskey、skey 过期校验、预取绑定角色）。"""
    import djc_helper

    if account.login_mode == account.login_mode_by_hand:
        # 不支持 by_hand，自动迁移为 qr_login
        account.login_mode = account.login_mode_qr_login
    helper = djc_helper.DjcHelper(account, common_cfg, None)
    ai = account.account_info
    login_msg = "使用本地缓存的登录态"
    if not (ai.has_login() and ai.skey):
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
        if not (ai.has_login() and ai.skey):
            return False, "登录未完成（可能需要人工完成验证码或超时）"
        login_msg = "登录成功"

    # 对齐 PC check_all_skey_and_pskey：启动时预取 pskey、校验 skey 是否过期（过期则重新登录）、预取绑定角色
    try:
        helper.fetch_pskey()
        helper.check_skey_expired()
        helper.get_bind_role_list(print_warning=False)
    except Exception as e:
        return False, f"启动预检失败: {e!r}"
    return True, login_msg


def _run_one_account(account, common_cfg, buy_info, parallel_mode: bool = False) -> dict:
    """单账号执行其全部活动；parallel_mode=True 表示与其他账号并发（多账号并发模式）。"""
    import djc_helper

    # 每账号独立副本，避免并发修改共享的配置对象
    acc = copy.deepcopy(account)
    common = copy.deepcopy(common_cfg)
    buy = copy.deepcopy(buy_info)
    out = {"account": acc.name, "ok": True, "activities": [], "stopped": False}

    with _RUN_PROGRESS_LOCK:
        total_accounts = int(_RUN_PROGRESS_STATE.get("total") or 0)
        account_index = int(_RUN_PROGRESS_STATE.get("index_by_name", {}).get(acc.name, 0))

    helper = djc_helper.DjcHelper(acc, common, buy)
    acts = helper.get_activity_funcs_to_run(buy)
    act_total = len(acts)
    call("runtime.log", {"level": "INFO", "text": f"[{acc.name}] 待运行活动 {act_total} 个"}, timeout=30)
    if act_total == 0:
        _emit_run_progress(
            phase="running",
            account=acc.name,
            account_index=account_index,
            account_count=total_accounts,
            progress=(
                int(((account_index - 1) / max(1, total_accounts)) * 1000)
                if account_index > 0 and total_accounts > 0
                else 0
            ),
        )
    for act_i, (act_name, act_func) in enumerate(acts):
        if _STOP_EVENT.is_set():
            out["stopped"] = True
            call("runtime.log", {"level": "WARN", "text": f"[{acc.name}] 收到停止请求，跳过剩余活动"}, timeout=30)
            break
        if parallel_mode:
            with _RUN_PROGRESS_LOCK:
                done_accounts = int(_RUN_PROGRESS_STATE.get("done") or 0)
            progress_permille = int(done_accounts * 1000 / max(1, total_accounts))
        else:
            frac = 0.0
            if total_accounts > 0 and account_index > 0:
                frac = ((account_index - 1) + (act_i / max(1, act_total))) / total_accounts
            progress_permille = int(max(0.0, min(1.0, frac)) * 1000)
        _emit_run_progress(
            phase="running",
            account=acc.name,
            account_index=account_index,
            account_count=total_accounts,
            activity=act_name,
            activity_index=act_i + 1,
            activity_count=act_total,
            progress=progress_permille,
        )
        call("runtime.log", {"level": "INFO", "text": f"[{acc.name}] 开始活动: {act_name}"}, timeout=30)
        try:
            djc_helper.run_act(acc, common, buy, act_name, act_func.__name__)
            out["activities"].append({"act": act_name, "ok": True})
        except Exception as e:
            call("runtime.log", {"level": "ERROR", "text": f"[{acc.name}] 活动 {act_name} 失败: {e}"}, timeout=30)
            out["activities"].append({"act": act_name, "ok": False, "error": str(e)})
    out["ok"] = all(x["ok"] for x in out["activities"]) if out["activities"] else True
    with _RUN_PROGRESS_LOCK:
        _RUN_PROGRESS_STATE["done"] = int(_RUN_PROGRESS_STATE.get("done") or 0) + 1
        if out["ok"]:
            _RUN_PROGRESS_STATE["ok"] = int(_RUN_PROGRESS_STATE.get("ok") or 0) + 1
        done_accounts = int(_RUN_PROGRESS_STATE.get("done") or 0)
    if parallel_mode and total_accounts > 0:
        _emit_run_progress(
            phase="running",
            account="",
            account_index=0,
            account_count=total_accounts,
            done_accounts=done_accounts,
            progress=int(done_accounts * 1000 / total_accounts),
        )
    return out


def _make_compat_cfg(cfg, accounts=None):
    """供 PC main_def 辅助流程使用的配置副本：关闭多进程池分支并限定到本次实际可运行的账号。"""
    compat = copy.copy(cfg)
    compat.common = copy.deepcopy(cfg.common)
    compat.common.enable_multiprocessing = False
    compat.common.enable_super_fast_mode = False
    compat.account_configs = list(accounts) if accounts is not None else list(cfg.account_configs)
    return compat


def _run_startup_chores(cfg) -> None:
    """启动杂务：数据库版本迁移 + 日志目录清理（对齐 PC main.py 的启动/运行清理逻辑）。"""
    try:
        from db_def import try_migrate_db

        try_migrate_db()
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"数据库迁移失败: {e}")
    try:
        from log import log_directory
        from util import MiB, clean_dir_to_size

        log_size = int(getattr(cfg.common, "max_logs_size", 1024)) * MiB
        keep_size = int(getattr(cfg.common, "keep_logs_size", 512)) * MiB
        clean_dir_to_size(log_directory, log_size, keep_size)
        utils_log_dir = os.path.join("utils", log_directory)
        if os.path.isdir(utils_log_dir):
            clean_dir_to_size(utils_log_dir, log_size, keep_size)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"清理日志目录失败: {e}")


def _backup_dir() -> str:
    return os.path.join("config_backups")


def _list_config_backups() -> list[dict]:
    backup_dir = _backup_dir()
    if not os.path.isdir(backup_dir):
        return []
    items = []
    for name in os.listdir(backup_dir):
        if not name.endswith(".toml"):
            continue
        path = os.path.join(backup_dir, name)
        if not os.path.isfile(path):
            continue
        stat = os.stat(path)
        items.append(
            {
                "name": name,
                "size": stat.st_size,
                "mtime": datetime.datetime.fromtimestamp(stat.st_mtime).strftime("%Y-%m-%d %H:%M:%S"),
            }
        )
    items.sort(key=lambda item: item["name"], reverse=True)
    return items


def _backup_config_before_save() -> None:
    path = _config_path()
    if not os.path.isfile(path):
        return
    try:
        backup_dir = _backup_dir()
        os.makedirs(backup_dir, exist_ok=True)
        stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
        dst = os.path.join(backup_dir, f"config_{stamp}.toml")
        if not os.path.exists(dst):
            shutil.copyfile(path, dst)
        backups = sorted(f for f in os.listdir(backup_dir) if f.endswith(".toml"))
        for old in backups[:-10]:
            try:
                os.remove(os.path.join(backup_dir, old))
            except OSError:
                pass
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"备份配置失败: {e}")


def cmd_config_list_backups(params: dict) -> dict:
    return {"ok": True, "backups": _list_config_backups()}


def cmd_config_backup_now(params: dict) -> dict:
    _backup_config_before_save()
    return {"ok": True, "backups": _list_config_backups()}


def cmd_config_restore_backup(params: dict) -> dict:
    with _STATE_LOCK:
        if bool(_STATE["running"]):
            raise RuntimeError("任务运行中，禁止恢复配置备份")
    name = os.path.basename(str(params.get("name") or "").strip())
    if not name or not name.endswith(".toml"):
        raise ValueError("无效的备份文件名")
    src = os.path.join(_backup_dir(), name)
    if not os.path.isfile(src):
        raise FileNotFoundError(f"备份不存在: {name}")
    try:
        with open(src, encoding="utf-8") as f:
            text = f.read()
        toml.loads(text)
    except Exception as e:  # noqa: BLE001
        raise ValueError(f"备份文件无效: {e}") from e
    _backup_config_before_save()
    _atomic_write_text(_config_path(), text)
    import config as config_mod

    config_mod.load_config(reset_before_load=True)
    return {"ok": True, "name": name, "backups": _list_config_backups()}


def _check_djc_role_binding(compat_cfg) -> bool:
    """移动端版 check_djc_role_binding：存在未绑定账号时提示并返回 False（对齐 PC 未绑定不继续的语义）。"""
    import djc_helper
    from util import async_message_box, show_head_line

    try:
        show_head_line("启动时检查各账号是否在道聚城绑定了dnf账号和任意手游账号")
        not_binded = []
        for idx, account in enumerate(compat_cfg.account_configs, start=1):
            if not account.is_enabled():
                continue
            _bridge_log("WARN", f"------------检查第{idx}个账户({account.name}------------")
            if getattr(account, "cannot_bind_dnf_v2", False):
                async_message_box(
                    (
                        f"账号 {account.name} 目前配置为 【无法在道聚城绑定dnf】，将跳过检查dnf角色绑定流程。\n"
                        "如果并未在道聚城绑定dnf角色，将无法完成自动绑定活动角色以及领取奖励；\n"
                        "这个开关主要用于被风控不能注册dnf账号的小号（作为抽卡等活动的工具人）。"
                    ),
                    f"禁用道聚城绑定后果提示_{account.name}",
                    show_once=True,
                )
            helper = djc_helper.DjcHelper(account, compat_cfg.common)
            if not helper.check_djc_role_binding():
                not_binded.append((account.name, account.qq()))
        if not_binded:
            lines = "\n".join(f"- {name}（QQ {qq}）" for name, qq in not_binded)
            msg = (
                "以下账号未在道聚城绑定【dnf】或【任意手游】角色，本次运行已中止：\n"
                f"{lines}\n\n"
                "请前往道聚城App绑定对应角色；若该账号不需要道聚城相关功能，可在账号配置中勾选【无法在道聚城绑定dnf】，"
                "并将【完成礼包达人任务的手游名称】设为【无】，或在【角色绑定】中本地配置领奖角色；"
                "完成修改并保存后请重新运行。"
            )
            _bridge_log("WARN", msg)
            async_message_box(msg, "道聚城绑定检查提醒")
            return False
        return True
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"道聚城绑定检查失败: {e}")
        # 检查本身出错（如网络异常）时不阻塞运行，仅记录告警
        return True


_MOBILE_TIPS = {
    "查看公告": (
        "公告会通过小助手弹窗告知；错过后可以在【其他功能 → 查看公告】中查看当前与历史公告，"
        "后续遇到公告中提及的问题时可以在这里快速找到对应公告。"
    ),
    "使用教程": (
        "手机端可在【其他功能 → 帮助与教程】查看使用教程（文字版/视频版）；"
        "电脑端生成的配置二维码可以在【账号 → 扫码导入配置】直接导入。"
    ),
    "助手编年史": (
        "dnf助手签到任务和浏览咨询详情页请使用auto.js等自动化工具来模拟打开助手去执行对应操作，当然也可以每天手动打开助手点一点-。-\n"
        "也就是说，小助手不会帮你*完成*上述任务的条件，只会在你完成条件的前提下，替你去领取任务奖励\n"
        "此外，如果想要自动领取等级奖励，请把配置中助手相关的所有配置项都填上"
    ),
    "26.11 卡赞联动活动": (
        "有个卡赞联动活动，需要在页面绑定手机号进行预约，然后领取奖励，请自行参与\n"
        "https://kazan.qq.com/act/a20251210milestone/"
    ),
}


def _show_first_run_tips(cfg) -> None:
    """移动端版首次运行提示（对齐 PC check_first_run 的隐私须知、自动登录利弊与教程引导，各展示一次）。"""
    import util
    from first_run import is_first_run

    try:
        if is_first_run("show_tip_init"):
            util.message_box(
                "『重要』与个人隐私有关的skey相关说明\n"
                "1. skey是腾讯QQ系应用的通用鉴权票据，其中可能包含的风险，请搜索《腾讯skey》后自行评估\n"
                "2. skey有过期时间，目前根据测试来看应该是几个小时到一天。小助手默认先尝试手机 QQ 一键授权登录（需在 QQ 页点「同意」，若觉得麻烦可在【公共配置 → 登录】关闭并改用账号密码自动登录）；"
                "登录态过期时会自动重新登录，仅在一键授权（需在手机 QQ 授权页点「同意」）或需要验证码时需手动确认\n"
                "3. 小助手仅在本机使用skey进行必要操作，用于领取各种网页蚊子腿的必要逻辑，不会上传到与此无关的服务器；"
                "账号配置与登录票据都保存在本机应用数据目录中\n"
                "4. 如果感觉有风险，请及时停止使用本软件，避免后续问题",
                "使用须知",
            )
        if is_first_run("show_tip_document"):
            util.message_box(
                "如果使用过程中有任何疑惑，或者相关功能想要调整，可以在【其他功能 → 帮助与教程】查看使用教程（文字版/视频版）；"
                "在电脑端配置好后，也可以通过【账号 → 扫码导入配置】导入电脑配置。",
                "引导查看相关教程",
            )
        if cfg.has_any_account_auto_login() and is_first_run("show_tip_auto_login_mode"):
            util.message_box(
                "自动登录需要在本机配置文件中明文保存账号和密码，利弊如下，请仔细权衡后再决定是否使用\n"
                "弊：\n"
                "    1. 需要填写账号和密码，有潜在泄漏风险\n"
                "    2. 需要明文保存到本机，可能被他人窥伺\n"
                "    3. 涉及账号密码，总之很危险<_<\n"
                "利：\n"
                "    1. 无需手动操作，一劳永逸\n\n"
                "若觉得有任何不妥，强烈建议改用「一键登录」模式（无需在配置中保存账号密码，但每次需在手机 QQ 授权页点「同意」）",
                "自动登录须知",
            )
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示首次使用提示失败: {e}")


def _show_mobile_tips(compat_cfg) -> None:
    """移动端版 show_tips：替换 PC 专属文案（工具下载 chrome/autojs、配置工具按钮位置等）。"""
    try:
        from util import message_box

        for title, tip in _MOBILE_TIPS.items():
            msg = str(tip).rstrip("\n").replace("\n", "\n\n") + "\n"
            message_box(msg, f"一些小提示_{title}", show_once=True, follow_flag_file=False)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示小提示失败: {e}")


def _show_extra_infos_mobile(compat_cfg) -> None:
    """对齐 PC show_extra_infos：活动信息、未来常规活动预估（原生卡片）与移动端版小提示。"""
    try:
        from main_def import get_user_buy_info

        b = get_user_buy_info(compat_cfg.get_qq_accounts(), show_dlc_info=False)
        _show_activity_overview_card_mobile(compat_cfg, b, "运行后活动概览", "after")
        _show_expected_card_mobile("运行后常规活动预估", "after")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示运行后活动概览失败: {e}")
    _show_mobile_tips(compat_cfg)


def _show_parallel_tips(cfg, enable_mp: bool, super_fast: bool, pool_size: int) -> None:
    """对齐 PC show_multiprocessing_info 与超快速模式副作用提醒（文案适配移动端线程池）。"""
    try:
        if enable_mp and pool_size > 1:
            if super_fast:
                _bridge_log(
                    "INFO",
                    f"当前已开启多账号并发与活动级并行（超快速模式），并发池大小 {pool_size}，将并行运行所有账号的各个活动",
                )
            else:
                _bridge_log(
                    "INFO",
                    f"当前已开启多账号并发，并发池大小 {pool_size}，将并行运行各个账号（账号内活动串行）",
                )
            from util import message_box

            message_box(
                f"当前已开启多账号并发（并发池大小 {pool_size}）"
                + (
                    "，并开启了活动级并行（超快速模式）。\n\n"
                    if super_fast
                    else "，未开启活动级并行（超快速模式）。\n\n"
                )
                + "如果运行时出现请求过快、单次可能漏奖励、手机发热或卡顿等情况，"
                "可以在【公共配置 → 并发】中调小并发池大小，或关闭活动级并行/多账号并发（仅影响运行速度，不影响活动本身）。",
                "并发配置提示",
                show_once=True,
            )
            from first_run import is_monthly_first_run

            if is_monthly_first_run("每月提醒：多进程模式可能漏奖励"):
                message_box(
                    "经反馈发现，活动级并行（超快速模式）下单次运行时可能会漏奖励。"
                    "大概率是因为部分活动会共享请求CD，而超快速模式下，所有活动会并行执行，"
                    "导致可能部分请求因超出频率而失败。\n\n"
                    "可采取下列方式：\n"
                    "1. 每天多运行几次，这样基本都能领全，而且每次运行时间比较快\n\n"
                    "2. 调小并发池大小\n"
                    "默认设置的并发数可能比较大，调小一点可能能缓解这个，代价是运行会慢一些\n\n"
                    "3. 关闭活动级并行，仅保留多账号并发\n"
                    "速度会比超快速模式慢不少，但是因为请求过快而单次领不全的概率会大幅下降\n\n"
                    "4. 关闭多账号并发\n"
                    "速度会显著变慢，但是基本不会出现请求过快而领不全奖励的问题了\n\n"
                    "相关配置位置：配置页 → 公共配置 → 并发",
                    "活动级并行（超快速模式）副作用",
                )
        else:
            _bridge_log("INFO", "未开启多账号并发，将串行运行各个账号；如需加快速度，可在【公共配置 → 并发】中开启")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示并发配置提示失败: {e}")


def _show_duration_hints(cfg, elapsed_seconds: float) -> None:
    """对齐 PC main_wrapper 的「用时过久提示」：运行超过 10 分钟且未同时开启并发相关选项时，每周提示一次。"""
    try:
        if elapsed_seconds <= 10 * 60:
            return
        if cfg.common.enable_multiprocessing and cfg.common.enable_super_fast_mode:
            return
        from first_run import is_weekly_first_run
        from util import message_box

        minutes = int(elapsed_seconds // 60)
        msg = (
            f"当前累计用时似乎很久({minutes}分钟)，是否要尝试在【公共配置 → 并发】中开启多账号并发与活动级并行（超快速模式）？\n"
            "多账号并发模式下，将并行运行不同账号的领取流程\n"
            "额外开启活动级并行（超快速模式），会进一步将不同账号的不同活动都并行领取，进一步加快领取速度\n\n"
            "如果需要开启，请在 配置页 → 公共配置 → 并发 中勾选【是否启用多账号并发】和【是否启用活动级并行（超快速模式）】"
        )
        _bridge_log("WARN", msg)
        if is_weekly_first_run("用时过久提示"):
            message_box(msg, "用时过久")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示用时过久提示失败: {e}")


def _show_alipay_redpacket_prompt(common_cfg) -> None:
    """对齐 PC show_ask_message_box：每周首次运行展示支付宝红包活动图片（本地开关与云端开关均开启时）。"""
    try:
        import random

        from config_cloud import config_cloud
        from first_run import is_weekly_first_run

        if not bool(getattr(common_cfg, "enable_alipay_redpacket_v3", True)):
            return
        if not bool(config_cloud().enable_alipay_redpacket):
            return
        if not is_weekly_first_run("支付宝红包活动"):
            return
        image = random.choice(["assets/alipay_redpacket_1.jpg", "assets/alipay_redpacket_2.jpg"])
        msg = (
            "现在支付宝有个红包活动，扫弹出来的这个二维码就可以领取一个红包，在便利店等实体店扫码就可以使用，购买小助手的时候似乎也可以使用。\n"
            "你使用后我会同时领到一个小红包，大家一起白嫖-。-\n\n"
            "如果不想看到该弹窗，可以前往 公共配置 → 其他，取消勾选【是否弹出支付宝红包活动图片】即可，否则将每周第一次运行时弹出一次0-0\n"
            "也可以随时在 付费相关 页点击「领取支付宝小红包」按钮查看红包二维码。"
        )
        call("ui.alert", {"title": "支付宝红包活动", "text": msg, "image": image}, timeout=600)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示支付宝红包活动提示失败: {e}")


def _show_startup_prompts_async(cfg) -> None:
    """对齐 PC 启动时的首次须知、公告弹窗、新版本内容提示与版本过旧提醒（后台线程，不阻塞运行）。"""
    common_cfg = cfg.common

    def _worker():
        import util

        _show_first_run_tips(cfg)
        _show_alipay_redpacket_prompt(common_cfg)
        try:
            from notice import NoticeManager

            manager = NoticeManager()
            valid = [n for n in manager.notices if n.need_show()]
            _bridge_log("INFO", f"发现 {len(valid)} 个新公告")
            for i, notice in enumerate(valid):
                util.message_box(
                    notice.message,
                    f"公告({i + 1}/{len(valid)}) - {notice.title}",
                    open_url=notice.open_url,
                    follow_flag_file=False,
                )
            _bridge_log("INFO", "所有需要展示的公告均已展示完毕")
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"展示公告失败: {e}")

        try:
            from first_run import is_first_run
            from version import now_version

            if is_first_run(f"print_update_message_v{now_version}"):
                try:
                    import update as update_mod

                    ui = update_mod.get_update_info(common_cfg)
                    util.message_box(
                        f"新版本v{ui.latest_version}已更新完毕，具体更新内容展示如下，以供参考：\n{ui.update_message}",
                        "新版本更新内容",
                    )
                except Exception as e:  # noqa: BLE001
                    _bridge_log("WARN", f"新版本首次运行获取更新内容失败，请自行查看CHANGELOG.MD: {e}")
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"新版本内容提示失败: {e}")

        try:
            import update as update_mod
            from first_run import is_weekly_first_run
            from version import now_version, ver_time

            days = update_mod.get_time_since_last_update().days
            if days >= 45 and is_weekly_first_run(f"notify_manual_update_if_can_not_connect_github_v{now_version}"):
                msg = (
                    f"当前版本更新于{ver_time}，距今已有{days}天。\n"
                    "如果是因为网络问题一直无法自动更新，可能已经有新版本，建议在群公告或网盘中确认是否有更新版本。\n"
                    "如果网盘中没有更新版本，说明这段时间没有新活动或修复，可忽略本提示。"
                )
                _bridge_log("WARN", msg)
                netdisk_link = str(getattr(common_cfg, "netdisk_link", ""))
                util.message_box(msg, "当前版本似乎太老了，请按提示确认是否存在更新的版本", open_url=netdisk_link)
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"版本过旧提醒失败: {e}")

    threading.Thread(target=_worker, daemon=True, name="djc-startup-prompts").start()


def _emit_overview_card(kind: str, title: str, group: str, data: dict) -> None:
    call("runtime.card", {"kind": kind, "title": title, "group": group, "data": data}, timeout=10)


def _cell_to_ansi_text(v) -> str:
    """兼容 padLeftRight 的三元 tuple 单元格 (文本, 前景色, 行色)，输出带前景色的 ANSI 文本。"""
    if isinstance(v, (list, tuple)) and len(v) >= 2:
        return f"{v[1]}{v[0]}"
    return str(v)


def _show_sas_card_mobile(cfg, buy_info, title: str, group: str) -> None:
    from mobile_adapter.platform import strip_ansi

    from main_def import SAS_COLUMN_SPECS, collect_sas_rows, has_any_account_in_normal_run

    if not has_any_account_in_normal_run(cfg):
        return
    rows = collect_sas_rows(cfg, buy_info)
    cols_out = [
        {"key": spec[0], "label": spec[4] or spec[1], "group": spec[3], "width": spec[2]} for spec in SAS_COLUMN_SPECS
    ]
    out_rows = []
    for r in rows:
        cells = []
        for idx_c in range(len(SAS_COLUMN_SPECS)):
            v = r[idx_c] if idx_c < len(r) else ""
            s = _cell_to_ansi_text(v)
            plain = strip_ansi(s).strip()
            is_warn = ("过期" in plain) or ("失败" in plain) or ("未配置" in plain)
            cells.append({"v": s, "warn": is_warn})
        out_rows.append(cells)
    _emit_overview_card("account_overview", title, group, {"cols": cols_out, "rows": out_rows})


def _show_activity_overview_card_mobile(cfg, buy_info, title: str, group: str) -> None:
    """保留 PC 运行前活动概览的登录态预检副作用，再以原生卡片展示免费/付费活动与未付费提示。"""
    import djc_helper

    djc = djc_helper.DjcHelper(cfg.get_any_enabled_account(), cfg.common)
    djc.fetch_pskey()
    djc.check_skey_expired()
    djc.get_bind_role_list()

    free_items = djc.collect_activity_summary_items(djc.free_activities())
    paid_items = djc.collect_activity_summary_items(djc.payed_activities())
    notice = ""
    if not buy_info.is_active():
        if getattr(buy_info, "total_buy_month", 0) != 0:
            notice = f"账号{buy_info.qq}的付费内容已到期，到期时间点为{buy_info.expire_at}。"
        else:
            notice = f"账号{buy_info.qq}未购买付费内容。"
        notice += "\n未购买或已过期的短期付费活动将被跳过，2021-02-06 之前的长期免费活动不受影响。可在下方查看具体受影响的短期付费活动。"
    _emit_overview_card("activity_overview", title, group, {"free": free_items, "paid": paid_items, "notice": notice})


def _show_expected_card_mobile(title: str, group: str) -> None:
    from main_def import collect_following_regular_activity_expected

    items = collect_following_regular_activity_expected()
    _emit_overview_card("expected_activities", title, group, {"items": items})


def _show_buy_card_mobile(buy_info, title: str, group: str) -> None:
    active = bool(buy_info.is_active())
    monthly_txt = "按月付费未激活"
    if getattr(buy_info, "total_buy_month", 0) != 0:
        if active:
            rt = buy_info.remaining_time()
            monthly_txt = f"剩余 {rt.days}天{rt.seconds // 3600}小时"
        else:
            monthly_txt = "按月付费已过期"

    def _rec_to_dict(item):
        if isinstance(item, str):
            return {"placeholder": item}
        return {
            "buyAt": str(getattr(item, "buy_at", "")),
            "reason": str(getattr(item, "reason", "")),
            "month": getattr(item, "buy_month", 0),
        }

    has_records = bool(getattr(buy_info, "buy_records", None))
    records_default = [_rec_to_dict(x) for x in buy_info.get_display_records()] if has_records else []
    records_all = [_rec_to_dict(x) for x in buy_info.buy_records] if has_records else []
    data = {
        "active": active,
        "expireAt": str(getattr(buy_info, "expire_at", "")),
        "totalMonths": getattr(buy_info, "total_buy_month", 0),
        "remainText": monthly_txt,
        "qq": str(getattr(buy_info, "qq", "")),
        "gameQqs": [str(x) for x in (getattr(buy_info, "game_qqs", None) or [])],
        "hasRecords": has_records,
        "recordsDefault": records_default,
        "recordsAll": records_all,
        "notes": str(buy_info.notes_description()).strip(),
    }
    _emit_overview_card("buy_info", title, group, data)


def _show_pay_info_mobile(compat_cfg, buy_info) -> None:
    """对齐 PC show_pay_info：重新查询付费信息、展示详情并在到期/即将到期时用移动端弹窗提示。"""
    from first_run import is_daily_first_run, is_weekly_first_run
    from main_def import get_user_buy_info
    from util import message_box

    latest_buy = buy_info
    try:
        latest_buy = get_user_buy_info(compat_cfg.get_qq_accounts())
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"运行结束查询付费信息失败: {e}")
    try:
        _show_buy_card_mobile(latest_buy, "运行后付费信息", "after")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示付费信息失败: {e}")
    try:
        expired = not latest_buy.is_active()
        will_expired_soon = latest_buy.will_expire_in_days(compat_cfg.common.notify_pay_expired_in_days)
        if (expired and is_weekly_first_run("show_buy_info_expired")) or (
            will_expired_soon and is_daily_first_run("show_buy_info_will_expired_soon")
        ):
            if expired:
                ctx = f"账号{latest_buy.qq}的付费内容已到期，到期时间点为{latest_buy.expire_at}。"
            else:
                rt = latest_buy.remaining_time()
                ctx = f"按月付费即将在{rt.days}天后过期（{latest_buy.expire_at}）。"
            msg = (
                f"{ctx}\n"
                "2021-02-06之后添加的短期付费活动在未付费期间会被跳过。\n"
                "如需继续使用付费活动，可查看「付费指引」进行续费；无需付费功能可忽略本提示。"
            )
            message_box(msg, "付费提示", open_url=_EXTERNAL_LINKS.get("payGuide", ""))
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"付费到期提示失败: {e}")
    # 对齐 PC show_buy_info(need_show_message_box=True)：已付费且非卡密/直接自助购买的用户每周提示一次自助续费
    try:
        has_use_card_secret = False
        for record in getattr(latest_buy, "buy_records", []) or []:
            if getattr(record, "reason", "") in ("卡密自助购买", "直接自助购买"):
                has_use_card_secret = True
                break
        from util import use_by_myself

        if (
            not use_by_myself()
            and getattr(latest_buy, "total_buy_month", 0) > 0
            and not has_use_card_secret
            and is_weekly_first_run("每周提示一次已付费用户续费可使用卡密或直接付费来自助操作")
        ):
            message_box(
                "现已添加新的付费方案，可在一分钟内自助完成付费和激活对应功能（自动更新或按月付费）。\n"
                "如果想要付费或者续费可以选择这个方案~ 可以在【付费相关】页自助操作，详情请查看付费指引~",
                "新增付费方案",
                follow_flag_file=False,
            )
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示新增付费方案提示失败: {e}")


def _run_accounts_task_parallel(ready_accounts, common_cfg, buy_info, max_workers: int) -> list:
    """活动级并行：把每个 (账号, 活动) 作为独立任务提交到线程池（对应 PC 超快速模式）。"""
    import djc_helper

    result_map = {a.name: {"account": a.name, "ok": True, "activities": [], "stopped": False} for a in ready_accounts}
    result_lock = threading.Lock()

    probe_acc = copy.deepcopy(ready_accounts[0])
    probe_buy = copy.deepcopy(buy_info)
    probe_helper = djc_helper.DjcHelper(probe_acc, copy.deepcopy(common_cfg), probe_buy)
    act_defs = [(name, func.__name__) for name, func in probe_helper.get_activity_funcs_to_run(probe_buy)]
    _bridge_log(
        "INFO",
        f"活动级并发运行：{len(ready_accounts)} 个账号 × {len(act_defs)} 个活动，线程池大小 {max_workers}",
    )
    for a in ready_accounts:
        _bridge_log("INFO", f"[{a.name}] 待运行活动 {len(act_defs)} 个")

    tasks = []
    for a in ready_accounts:
        for idx, (act_name, act_func_name) in enumerate(act_defs):
            tasks.append(
                (
                    a.name,
                    copy.deepcopy(a),
                    copy.deepcopy(common_cfg),
                    copy.deepcopy(buy_info),
                    act_name,
                    act_func_name,
                    idx,
                )
            )
    total_tasks = len(tasks)
    total_accounts = len(ready_accounts)
    total_acts = len(act_defs)
    progress_done = [0]
    with _RUN_PROGRESS_LOCK:
        index_by_name = dict(_RUN_PROGRESS_STATE.get("index_by_name") or {})

    def _emit_task_progress(account_name, act_name, act_i, done_count):
        _emit_run_progress(
            phase="running",
            account=account_name,
            account_index=int(index_by_name.get(account_name, 0)),
            account_count=int(total_accounts),
            activity=act_name,
            activity_index=act_i + 1,
            activity_count=int(total_acts),
            progress=int(done_count * 1000 / max(1, total_tasks)),
        )

    _emit_run_progress(
        phase="running",
        account=ready_accounts[0].name if ready_accounts else "",
        account_index=1 if ready_accounts else 0,
        account_count=total_accounts,
        progress=0,
    )

    def _run_task(account_name, acc, common, buy, act_name, act_func_name, idx):
        entry = {"act": act_name, "ok": True, "_idx": idx}
        if _STOP_EVENT.is_set():
            entry.update({"ok": False, "skipped": True, "error": "已停止"})
            with result_lock:
                res = result_map[account_name]
                res["stopped"] = True
                res["activities"].append(entry)
                progress_done[0] += 1
                done_count = progress_done[0]
            _emit_task_progress(account_name, act_name, idx, done_count)
            return
        with result_lock:
            start_done = progress_done[0]
        _emit_task_progress(account_name, act_name, idx, start_done)
        _bridge_log("INFO", f"[{account_name}] 开始活动: {act_name}")
        try:
            djc_helper.run_act(acc, common, buy, act_name, act_func_name)
        except Exception as e:  # noqa: BLE001
            entry.update({"ok": False, "error": str(e)})
            _bridge_log("ERROR", f"[{account_name}] 活动 {act_name} 失败: {e}")
        with result_lock:
            result_map[account_name]["activities"].append(entry)
            progress_done[0] += 1
            done_count = progress_done[0]
        _emit_task_progress(account_name, act_name, idx, done_count)

    with ThreadPoolExecutor(max_workers=max(1, max_workers), thread_name_prefix="djc-task") as pool:
        futs = [
            pool.submit(_run_task, name, acc, common, buy, act_name, act_func_name, idx)
            for name, acc, common, buy, act_name, act_func_name, idx in tasks
        ]
        for fut in as_completed(futs):
            try:
                fut.result()
            except Exception as e:  # noqa: BLE001
                _bridge_log("ERROR", f"并发任务异常: {e}")

    results = []
    for a in ready_accounts:
        res = result_map[a.name]
        res["activities"].sort(key=lambda item: item.get("_idx", 0))
        for item in res["activities"]:
            item.pop("_idx", None)
        res["ok"] = all(x["ok"] for x in res["activities"]) if res["activities"] else True
        results.append(res)
    return results


def _run_post_steps(compat_cfg, buy_info) -> None:
    """全部账号运行完成后的 PC 对齐流程：编年史补领、心悦组队领奖、集卡赠送/展示、概览与付费提示。"""
    import djc_helper
    import main_def

    if not _STOP_EVENT.is_set():
        if getattr(
            compat_cfg.common, "try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once", False
        ):
            try:
                main_def.try_take_dnf_helper_chronicle_task_awards_again_after_all_accounts_run_once(
                    compat_cfg, buy_info
                )
            except Exception as e:  # noqa: BLE001
                _bridge_log("WARN", f"全部账号运行后再次领取编年史奖励失败: {e}")

        try:
            main_def.try_take_xinyue_team_award(compat_cfg, buy_info)
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"领取心悦组队奖励失败: {e}")

        ark_enabled = False
        try:
            ark_enabled = bool(djc_helper.is_ark_lottery_enabled())
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"判断集卡活动是否启用失败: {e}")

        if ark_enabled:
            try:
                main_def.auto_send_cards(compat_cfg)
            except Exception as e:  # noqa: BLE001
                _bridge_log("WARN", f"自动赠送卡片失败: {e}")

        try:
            _show_extra_infos_mobile(compat_cfg)
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"展示额外信息失败: {e}")

        _show_pay_info_mobile(compat_cfg, buy_info)

        try:
            main_def.show_recommend_reward_tips(buy_info)
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"展示推荐奖励提示失败: {e}")

        try:
            _show_sas_card_mobile(compat_cfg, buy_info, "运行完毕账号概览", "after")
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"运行完毕展示账号概览失败: {e}")

        if ark_enabled:
            try:
                main_def.show_lottery_status(
                    "卡片赠送完毕后展示各账号抽卡卡片以及各礼包剩余可领取信息",
                    compat_cfg,
                    need_show_tips=True,
                )
            except Exception as e:  # noqa: BLE001
                _bridge_log("WARN", f"展示集卡剩余信息失败: {e}")


def _report_page_view(name: str) -> None:
    try:
        import ga
        from usage_count import increase_counter

        increase_counter(name=name, ga_type=ga.GA_REPORT_TYPE_PAGE_VIEW)
    except Exception:
        pass


def _report_usage_info_mobile(cfg) -> None:
    """上报使用信息；把 run_system 从 platform.system() 的笼统 Linux 改为 Flutter 传入的 Android/iOS。"""
    import platform as platform_mod

    import main_def

    from .platform import get_mobile_platform_name

    platform_name = get_mobile_platform_name()
    if not platform_name:
        main_def.try_report_usage_info(cfg)
        return
    orig_system = platform_mod.system
    platform_mod.system = lambda: platform_name  # type: ignore[assignment]
    try:
        main_def.try_report_usage_info(cfg)
    finally:
        platform_mod.system = orig_system


def _report_multiprocessing_usage(cfg) -> None:
    try:
        from multiprocessing import cpu_count

        from usage_count import increase_counter

        increase_counter(ga_category="enable_multiprocessing", name=cfg.common.enable_multiprocessing)
        increase_counter(ga_category="enable_super_fast_mode", name=cfg.common.enable_super_fast_mode)
        if cfg.common.enable_multiprocessing:
            increase_counter(ga_category="cpu_count", name=cpu_count())
            increase_counter(ga_category="raw_pool_size", name=cfg.common.multiprocessing_pool_size)
            increase_counter(ga_category="final_pool_size", name=cfg.get_pool_size())
    except Exception:
        pass


def _run_accounts(params: dict | None = None) -> dict:
    import config as config_mod
    import djc_helper  # noqa: F401
    import main_def
    from dao import BuyInfo
    from main_def import get_user_buy_info
    from util import uin2qq

    params = params or {}
    run_started_at = datetime.datetime.now()
    _report_page_view("run/begin")
    config_mod.load_config(reset_before_load=True)
    cfg = config_mod.config()
    _run_startup_chores(cfg)
    accounts = _select_accounts(cfg, params)
    if not accounts:
        return {"ok": False, "message": "没有有效账号，请先在配置界面添加账号并登录"}
    _emit_run_progress(phase="preparing", account_count=len(accounts), progress=0)
    try:
        _report_usage_info_mobile(cfg)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"上报使用信息失败: {e}")
    _show_startup_prompts_async(cfg)

    # 1) 启动预检：登录态、pskey/skey 过期校验、绑定角色、重复 QQ 检测（共享一块 WebView，登录锁内部串行）
    ready_accounts = []
    results = []
    qq2account: dict[str, str] = {}
    for idx, account in enumerate(accounts, start=1):
        if _STOP_EVENT.is_set():
            results.append({"account": account.name, "ok": False, "error": "已停止", "activities": []})
            continue
        _emit_run_progress(
            phase="login",
            account=account.name,
            account_index=idx,
            account_count=len(accounts),
            progress=int((idx - 1) * 1000 / max(1, len(accounts))),
        )
        ok, msg = _ensure_login(account, cfg.common)
        call("runtime.log", {"level": "INFO" if ok else "WARN", "text": f"[{account.name}] {msg}"}, timeout=15)
        if not ok:
            results.append({"account": account.name, "ok": False, "error": msg, "activities": []})
            continue
        qq = ""
        try:
            qq = uin2qq(account.account_info.uin)
        except Exception:
            qq = ""
        if qq and qq in qq2account:
            first_name = qq2account[qq]
            if not getattr(cfg.common, "disable_clear_login_status_when_duplicate_login", False):
                dup_msg = (
                    f"第{idx}个账号({account.name})的实际登录QQ {qq} 与账号({first_name})重复，可能重复扫描了同一个QQ。\n"
                    "将清除本地登录记录并中止本次运行，请重新运行并按顺序登录正确的账号。"
                )
                try:
                    from util import clear_login_status, message_box

                    message_box(dup_msg, "重复登录")
                    clear_login_status()
                except Exception as e:  # noqa: BLE001
                    _bridge_log("WARN", f"清理重复登录状态失败: {e}")
                results.append({"account": account.name, "ok": False, "error": "重复登录", "activities": []})
                return {"ok": False, "message": dup_msg, "accounts": results}
            dup_msg = (
                f"第{idx}个账号({account.name})的实际登录QQ {qq} 与账号({first_name})重复，可能重复扫描了同一个QQ。\n"
                "已禁用重复登录时清空状态的选项，将仅提示并继续运行。"
            )
            _bridge_log("WARN", dup_msg)
            try:
                from util import message_box

                message_box(dup_msg, "账号登录串号提醒")
            except Exception:
                pass
        if qq:
            qq2account[qq] = account.name
        ready_accounts.append(account)
    if not ready_accounts:
        if _STOP_EVENT.is_set():
            return {"ok": False, "message": "已停止", "accounts": results}
        return {"ok": False, "message": "所有账号均未完成登录", "accounts": results}
    if _STOP_EVENT.is_set():
        return {"ok": False, "message": "已停止", "accounts": results}
    _run_progress_reset(ready_accounts)
    _emit_run_progress(phase="preparing", account_count=len(ready_accounts), progress=0)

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
        _bridge_log("WARN", f"付费信息查询失败，按未付费继续: {e}")
        buy_info = BuyInfo()
    try:
        main_def.try_report_pay_info(cfg, buy_info)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"上报付费信息失败: {e}")

    compat_cfg = _make_compat_cfg(cfg, ready_accounts)

    # 3) 运行前检查与展示（对齐 PC main.py 流程）
    if not _check_djc_role_binding(compat_cfg):
        return {
            "ok": False,
            "message": "道聚城绑定检查未通过，本次运行已中止；请按提示修正后重新运行",
            "accounts": results,
        }
    try:
        _show_buy_card_mobile(buy_info, "付费信息（运行前）", "before")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示付费信息失败: {e}")
    try:
        _show_sas_card_mobile(compat_cfg, buy_info, "启动时账号概览", "before")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"启动时展示账号概览失败: {e}")
    try:
        main_def.try_join_xinyue_team(compat_cfg, buy_info)
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"尝试加入心悦固定队或在线匹配失败: {e}")
    try:
        _show_activity_overview_card_mobile(compat_cfg, buy_info, "活动概览（免费与短期付费）", "before")
        _show_expected_card_mobile("未来一年常规活动预估", "before")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"展示活动概览失败: {e}")

    # 4) 运行活动：并发口径对齐 PC 公共配置（多进程=多账号并发；超快速=活动级并行；进程池大小=并发上限）
    parallel = bool(params.get("parallel", True))
    override_workers = int(params.get("maxWorkers") or 0)
    enable_mp = bool(getattr(cfg.common, "enable_multiprocessing", True)) and parallel
    super_fast = bool(getattr(cfg.common, "enable_super_fast_mode", False)) and parallel
    if not parallel:
        pool_size = 0
    elif override_workers > 0:
        pool_size = override_workers
    elif enable_mp:
        pool_size = cfg.get_pool_size()
    else:
        pool_size = 0
    _report_multiprocessing_usage(cfg)
    _show_parallel_tips(cfg, enable_mp, super_fast, pool_size)
    run_results = []
    if not enable_mp or pool_size <= 1:
        for a in ready_accounts:
            try:
                run_results.append(_run_one_account(a, cfg.common, buy_info))
            except Exception as e:  # noqa: BLE001
                run_results.append({"account": a.name, "ok": False, "error": str(e), "activities": []})
    elif super_fast:
        run_results = _run_accounts_task_parallel(ready_accounts, cfg.common, buy_info, pool_size)
    else:
        with ThreadPoolExecutor(max_workers=pool_size, thread_name_prefix="djc-acct") as pool:
            futs = {pool.submit(_run_one_account, a, cfg.common, buy_info, True): a for a in ready_accounts}
            for fut in as_completed(futs):
                a = futs[fut]
                try:
                    run_results.append(fut.result())
                except Exception as e:  # noqa: BLE001
                    _bridge_log("ERROR", f"[{a.name}] 运行异常: {e}")
                    run_results.append({"account": a.name, "ok": False, "error": str(e), "activities": []})
    results.extend(run_results)

    # 5) 全部账号运行完毕后的收尾流程
    if not _STOP_EVENT.is_set():
        _emit_run_progress(phase="post", progress=1000)
        _run_post_steps(compat_cfg, buy_info)

    ok_accounts = sum(1 for r in results if r.get("ok"))
    total_seconds = (datetime.datetime.now() - run_started_at).total_seconds()
    _show_duration_hints(cfg, total_seconds)
    _report_page_view("run/end")
    try:
        from usage_count import increase_counter

        total_minutes = int(total_seconds) // 60
        increase_counter(ga_category="run_used_time_minutes", name=total_minutes)
    except Exception:
        pass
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
        try:
            import traceback

            from .platform import sanitize

            detail = traceback.format_exc()
            if len(detail) > 1800:
                detail = detail[-1800:]
            call(
                "ui.alert",
                {
                    "title": "运行出错",
                    "text": sanitize(
                        f"运行过程中出现了未预期的异常，本次运行已中断：\n\n{detail}\n\n"
                        "可以查看运行/日志页的完整日志；如无法解决，可截图反馈到 QQ 群。"
                    ),
                },
                timeout=10,
            )
        except Exception:
            pass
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
    """启动/结束时的更新检查，对齐 PC 口径：
    - 启动：DLC 用户只看 auto_update_on_start 并自动下载安装；非 DLC 按 check_update_on_start 提示手动更新；
    - 结束：Android 的 DLC 用户跳过（PC check_update 遇到 DLC 直接返回），非 DLC 与 iOS 的 DLC 用户按 check_update_on_end 提示；
    - 云端 try_auto_update_ignore_permission 命中时忽略本地开关/DLC 权限强制检查更新。
    """
    import config as config_mod

    _refresh_global_config_if_idle()
    cfg = config_mod.config()
    trigger = str(params.get("trigger") or "start")
    platform_name = str(params.get("platform") or "").strip().lower()
    is_ios = platform_name in ("ios", "iphone", "ipad")
    common = cfg.common

    def _skip(reason: str) -> dict:
        return {"ok": True, "should_download": False, "should_notify": False, "skipped": True, "reason": reason}

    forced = False
    try:
        from config_cloud import config_cloud
        from util import get_now
        from version import now_version

        forced = bool(config_cloud().try_auto_update_ignore_permission.can_ignore(now_version, get_now()))
        if forced:
            _bridge_log("WARN", "命中云端强制更新规则：无视本地开关与 DLC 权限检查新版本")
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"检查云端强制更新配置失败: {e}")

    has_dlc = False
    if not forced:
        qq_accounts = _collect_qq_accounts(cfg)
        if not qq_accounts:
            return _skip("no_accounts")
        try:
            from main_def import has_buy_auto_updater_dlc

            has_dlc = bool(has_buy_auto_updater_dlc(qq_accounts))
        except Exception as e:  # noqa: BLE001
            _bridge_log("WARN", f"自动更新：查询DLC权限失败: {e}")

        if trigger == "start":
            if has_dlc:
                # 对齐 PC try_auto_update：自动更新只看 auto_update_on_start，不受 check_update_on_start 限制
                if not bool(getattr(common, "auto_update_on_start", True)):
                    return _skip("auto_update_disabled")
            elif not bool(common.check_update_on_start):
                return _skip("check_disabled")
        else:
            if has_dlc and not is_ios:
                # 对齐 PC check_update：存在自动更新DLC时结束时不再检查/下载安装
                return _skip("dlc_no_end_update")
            if not bool(common.check_update_on_end):
                return _skip("check_disabled")

    try:
        check_res = cmd_update_check({"withDlc": False})
    except Exception as e:  # noqa: BLE001
        _bridge_log("WARN", f"更新检查失败: {e}")
        return {"ok": True, "should_download": False, "should_notify": False, "error": str(e)}

    need_update = bool(check_res.get("need_update")) and bool(check_res.get("latest_version"))
    result = {
        "ok": True,
        "need_update": need_update,
        "has_dlc": bool(has_dlc or forced),
        "forced": forced,
        "latest_version": check_res.get("latest_version", ""),
        "current_version": check_res.get("current_version", ""),
        "update_message": check_res.get("update_message", ""),
        "netdisk_link": check_res.get("netdisk_link", ""),
        "netdisk_passcode": check_res.get("netdisk_passcode", ""),
    }

    if forced or has_dlc:
        if need_update:
            _bridge_log(
                "INFO",
                f"{'强制更新' if forced else '自动更新'}：当前版本 v{check_res.get('current_version')}，发现新版本 v{check_res.get('latest_version')}",
            )
        if is_ios:
            # iOS 无法拉起系统安装器：统一走「发现新版本」提示并引导前往下载页
            result.update({"should_download": False, "should_notify": need_update})
        else:
            result.update({"should_download": need_update, "should_notify": False})
        return result

    # 非 DLC：对齐 PC check_update 的手动更新提示（仅提示并引导跳转下载页，不自动下载安装）
    if need_update:
        _bridge_log(
            "INFO",
            f"检查更新：当前版本 v{check_res.get('current_version')}，发现新版本 v{check_res.get('latest_version')}",
        )
    result.update({"has_dlc": False, "should_download": False, "should_notify": need_update})
    return result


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
    _STOP_EVENT.clear()
    mobile_qq.set_stop_check(_STOP_EVENT.is_set)
    ql = mobile_qq.QQLogin(cfg.common, window_index=1)
    ql.one_key_override = bool(params["one_key"]) if "one_key" in params else None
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


def cmd_debug_webview_state(params: dict) -> dict:
    """只读诊断：返回当前 WebView 的 URL/标题/正文片段/iframe 状态与 Cookie 名（不导航、不关闭、不脱敏外泄明文）。"""
    from .browser import MobileBrowser

    browser = MobileBrowser()
    js = (
        "JSON.stringify({u:location.href,t:document.title,"
        "body:((document.body&&document.body.innerText)||'').replace(/\\s+/g,' ').slice(0,300),"
        "iframes:Array.from(document.querySelectorAll('iframe')).map(f=>({"
        "src:(f.src||'').slice(0,200),w:f.offsetWidth,h:f.offsetHeight,"
        "visible:!!(f.offsetWidth||f.offsetHeight)})).slice(0,12)})"
    )
    try:
        return {
            "ok": True,
            "url": browser.current_url,
            "cookies": [
                {"name": c.get("name", ""), "domain": c.get("domain", ""), "len": len(c.get("value", ""))}
                for c in browser.get_cookies()
            ],
            "page": browser.eval_js(js),
        }
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": repr(e)}


def cmd_debug_bring_to_front(params: dict) -> dict:
    """调试：请求 Flutter 宿主把本 App 任务切回前台（验证 ui.bringToFront 链路）。"""
    try:
        call("ui.bringToFront", {}, timeout=5)
        return {"ok": True}
    except Exception as e:  # noqa: BLE001
        return {"ok": False, "error": repr(e)}


def cmd_debug_overview_preview(params: dict) -> dict:
    """调试用：推送一组概览卡片与分节标题到日志流（mock 或 live 数据），用于不跑活动预览手机概览排版。"""
    import datetime
    import types

    import util

    util.show_head_line("测试分节标题：手机概览排版预览")

    def make_rec(at, reason, month):
        return types.SimpleNamespace(buy_at=at, reason=reason, buy_month=month)

    mode = str(params.get("mode") or "mock")
    group = str(params.get("group") or "before")
    if mode == "live":
        import config as config_mod
        from main_def import get_user_buy_info

        config_mod.load_config(reset_before_load=True)
        cfg = config_mod.config()
        buy = get_user_buy_info(cfg.get_qq_accounts(), show_dlc_info=False)
        _show_buy_card_mobile(buy, "实时付费信息预览", group)
        _show_sas_card_mobile(cfg, buy, "实时账号概览预览", group)
        _show_activity_overview_card_mobile(cfg, buy, "实时活动概览预览", group)
        _show_expected_card_mobile("实时常规活动预估预览", group)
        return {"ok": True, "mode": mode}

    # mock 数据：覆盖异常红字、折叠购买记录、过期活动、长活动名、未付费提示等场景
    fake_records = [make_rec(f"2023-{(i % 12) + 1:02d}-15 12:00:00", "购买", i + 1) for i in range(12)]
    fake_buy = types.SimpleNamespace(
        qq="1054073896",
        expire_at="2109-06-01 06:35:44",
        total_buy_month=128,
        game_qqs=["3036079506", "1470237902", "1276170371"],
        buy_records=fake_records,
        is_active=lambda: True,
        remaining_time=lambda: datetime.timedelta(days=400, hours=5),
        get_display_records=lambda: [
            fake_records[0],
            fake_records[1],
            ".......... ........ 由于篇幅原因，中间省略若干月",
            fake_records[-3],
            fake_records[-2],
            fake_records[-1],
        ],
        notes_description=lambda: "\n通过配置工具直接购买或者使用卡密购买，无需私聊告知，等待10到20分钟左右后即可到账。\n\n如果是付款码付款的，请私聊联系确认。",
    )
    _show_buy_card_mobile(fake_buy, "付费信息（预览样例）", group)

    import main_def

    orig_collect = main_def.collect_sas_rows
    orig_has = main_def.has_any_account_in_normal_run
    try:
        main_def.has_any_account_in_normal_run = lambda c: True
        main_def.collect_sas_rows = lambda c, b: [
            [
                1,
                "风之凌殇",
                18109,
                "游戏家PRO",
                14,
                2638,
                "小号七号",
                "本周已领",
                2,
                "匹配成功",
                ("LV18(84/90)", "\x1b[1;32m", ""),
                86,
                "小号七号",
                17,
                "匹配成功",
                1673,
            ],
            [
                3,
                "小号七号",
                28248,
                "获取失败",
                0,
                0,
                "",
                "无队伍",
                0,
                "无资格",
                ("token已过期", "\x1b[1;36m", ""),
                0,
                "",
                1,
                "未开启",
                0,
            ],
        ]
        cfg_mock = types.SimpleNamespace(account_configs=[])
        _show_sas_card_mobile(cfg_mock, fake_buy, "账号概览（预览样例）", group)
    finally:
        main_def.collect_sas_rows = orig_collect
        main_def.has_any_account_in_normal_run = orig_has

    act_data = {
        "free": [
            {
                "idx": 1,
                "name": "道聚城",
                "end_time_str": "2028-01-01",
                "remaining_days": 366,
                "url": "https://daoju.qq.com/mall/",
                "expired": False,
                "line_color": "bold_green",
            },
            {
                "idx": 2,
                "name": "DNF地下城与勇士心悦特权专区超长名称测试换行显示效果",
                "end_time_str": "2028-01-01",
                "remaining_days": 366,
                "url": "https://act.xinyue.qq.com/act/a20231103dnf/index.html",
                "expired": False,
                "line_color": "bold_green",
            },
        ],
        "paid": [
            {
                "idx": 1,
                "name": "DNF井盖杯决斗场",
                "end_time_str": "2026-12-27",
                "remaining_days": -3,
                "url": "https://dnf.qq.com/cp/a20261126covers/",
                "expired": True,
                "line_color": "bold_black",
            },
            {
                "idx": 2,
                "name": "登仙录预热",
                "end_time_str": "2027-01-05",
                "remaining_days": 5,
                "url": "https://dnf.qq.com/cp/a20261218dxl/index.html",
                "expired": False,
                "line_color": "bold_green",
            },
        ],
        "notice": "",
    }
    _emit_overview_card("activity_overview", "活动概览（预览样例）", group, act_data)
    _emit_overview_card(
        "expected_activities",
        "未来一年常规活动预估（预览样例）",
        group,
        {
            "items": [
                {"idx": 1, "name": "春节", "start_time": "2027-01-14", "days": 14},
                {"idx": 2, "name": "五一", "start_time": "2027-04-26", "days": 116},
                {"idx": 3, "name": "周年庆", "start_time": "2027-06-12", "days": 163},
            ]
        },
    )
    if params.get("withResult") is True:
        _emit_overview_card(
            "run_result",
            "运行结果（预览样例）",
            "result",
            {
                "ok": True,
                "account_count": 2,
                "ok_accounts": 1,
                "stopped": False,
                "accounts": [
                    {
                        "account": "风之凌殇",
                        "ok": True,
                        "stopped": False,
                        "activities": [{"act": "道聚城", "ok": True}, {"act": "心悦战场", "ok": True}],
                    },
                    {
                        "account": "小号七号",
                        "ok": False,
                        "stopped": False,
                        "activities": [
                            {"act": "道聚城", "ok": True},
                            {"act": "心悦战场", "ok": False, "error": "token已过期，请重新登录"},
                        ],
                    },
                ],
            },
        )
        call(
            "ui.alert",
            {
                "title": "链接弹窗预览",
                "text": (
                    "公告：详细规则请查看 https://daoju.qq.com/mall/ 以及 "
                    "https://act.xinyue.qq.com/act/a20231103dnf/index.html。\n\n"
                    "需打开的网页链接为：https://daoju.qq.com/mall/"
                ),
            },
            timeout=5,
        )
    return {"ok": True, "mode": mode}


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
    bridge.register("config.listBackups", cmd_config_list_backups)
    bridge.register("config.backupNow", cmd_config_backup_now)
    bridge.register("config.restoreBackup", cmd_config_restore_backup)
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
    # 调试命令在 release 也注册（loopback 桥接已有 X-DJC-Token 鉴权，外部 App 无法调用），
    # 方便对 release 包做真机诊断；pending_tasks.json 需 debuggable 包（可用 --debug-release-sign 打同签名 debug 包）或经鉴权桥接触发。
    bridge.register("debug.djcProbe", cmd_debug_djc_probe)
    bridge.register("debug.pageProbe", cmd_debug_page_probe)
    bridge.register("debug.runJs", cmd_debug_run_js)
    bridge.register("debug.login", cmd_debug_login)
    bridge.register("debug.cookies", cmd_debug_cookies)
    bridge.register("debug.webviewState", cmd_debug_webview_state)
    bridge.register("debug.hint", cmd_debug_hint)
    bridge.register("debug.installApk", cmd_debug_install_apk)
    bridge.register("debug.overviewPreview", cmd_debug_overview_preview)
    bridge.register("debug.bringToFront", cmd_debug_bring_to_front)


def run_forever() -> None:
    bridge = get_bridge()
    register_handlers()
    port = bridge.start_command_server()
    bridge.notify_ready(port)
    call("runtime.log", {"level": "INFO", "text": f"Python 运行时就绪，命令端口 {port}"}, timeout=10)
    try:
        from usage_count import increase_counter

        increase_counter(ga_category="open_by", name="mobile", ga_misc_params={"dr": "mobile"})
    except Exception:
        pass
    bridge.wait_forever()

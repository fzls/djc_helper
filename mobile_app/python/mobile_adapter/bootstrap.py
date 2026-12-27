"""移动端 Python 启动引导：严格控制 stub / chdir / patch / 注入顺序。"""

from __future__ import annotations

import os
import shutil
import sys

from . import db_lock
from . import platform as mobile_platform
from . import stubs


def _seed_config(user_data_dir: str) -> None:
    target = os.path.join(user_data_dir, "config.toml")
    if os.path.isfile(target):
        return
    # 本地配置缺失时，优先从最近一次保存前的自动备份恢复（config_backups 目录）
    backup_dir = os.path.join(user_data_dir, "config_backups")
    if os.path.isdir(backup_dir):
        backups = sorted(f for f in os.listdir(backup_dir) if f.endswith(".toml"))
        if backups:
            shutil.copyfile(os.path.join(backup_dir, backups[-1]), target)
            return
    template = os.environ.get("DJC_MOBILE_CONFIG_TEMPLATE", "")
    if template and os.path.isfile(template):
        shutil.copyfile(template, target)
        return
    # 兜底：从默认 Config 生成带完整默认字段且无账号的配置
    import json

    import toml

    from config import Config
    from data_struct import to_raw_type

    cfg = Config()
    cfg.account_configs = []
    with open(target, "w", encoding="utf-8") as f:
        toml.dump(json.loads(json.dumps(to_raw_type(cfg))), f)


def bootstrap() -> str:
    # 1. stub 必须在任何核心模块导入前安装
    stubs.install_module_stubs()

    # 2. 切换到可写数据目录（const.py 导入时在此创建 .db_v2/.cached）
    user_data_dir = os.environ.get("DJC_MOBILE_DATA_DIR") or os.path.join(os.getcwd(), "mobile_data")
    os.makedirs(user_data_dir, exist_ok=True)
    os.chdir(user_data_dir)

    # 2.5 复制 reference_data 到可写数据目录（game_info.py / config.py 按相对 cwd 读取）
    src_ref = os.path.join(
        os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "_core", "utils", "reference_data"
    )
    dst_ref = os.path.join(user_data_dir, "utils", "reference_data")
    if os.path.isdir(src_ref) and not os.path.isdir(dst_ref):
        shutil.copytree(src_ref, dst_ref)

    # 3. 先导入 util 并替换平台函数（后续 from util import ... 才会绑定到新函数）
    import util

    mobile_platform.patch_util_platform_funcs(util)

    # 4. 替换 usage_count（server.py:5 已 from usage_count import increase_counter）
    import usage_count

    mobile_platform.patch_usage_count(usage_count)

    # 5. 安装三类写路径补丁（DBInterface / util.with_cache / urls 直接写）
    db_lock.install_db_locks(util=util)

    # 6. 注入同契约登录模块（必须在 stub/chdir/patch 之后导入）
    import mobile_adapter.qq_login as mobile_qq_login

    sys.modules["qq_login"] = mobile_qq_login

    # 7. 首启配置 seed（使用清洗后的 config.example.toml 或默认 Config()）
    _seed_config(user_data_dir)

    # 8. 日志/stdout 转发与敏感信息脱敏
    mobile_platform.install_log_and_stdout_bridge()

    # 9. 业务模块导入 + by_hand 保护性覆写 + 禁用退出杀进程
    import config as config_mod
    import djc_helper

    config_mod.g_exit_on_check_error = False

    def _unsupported_by_hand(self, window_index=1):
        raise RuntimeError("移动端不支持 by_hand 手动登录，请改用 qr_login 或 auto_login")

    djc_helper.DjcHelper.update_skey_by_hand = _unsupported_by_hand

    return user_data_dir

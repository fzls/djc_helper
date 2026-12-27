"""构建期同步根目录核心模块与资源到 mobile_app/python/_core/，并做顶层 import 闭包自检。

用法：python mobile_app/build/sync_core.py
"""
from __future__ import annotations

import ast
import os
import shutil
import sys
from pathlib import Path

MOBILE_APP = Path(__file__).resolve().parent.parent
REPO_ROOT = MOBILE_APP.parent
PYTHON_APP = MOBILE_APP / "python"
CORE_DIR = PYTHON_APP / "_core"

# 桌面专用或被移动端替换的模块，不同步
EXCLUDED_MODULES = {
    "config_ui",
    "main",
    "main_scf",
    "auto_updater",
    "auto_updater_demo",
    "qt_wrapper",
    "qt_collapsible_box",
    "qq_login",  # 由 mobile_adapter/qq_login.py 同契约注入
    "_build",
    "_package",
    "_create_patches",
    "_release",
    "_commit_new_version",
    "_gen_changelog_for_github_release",
    "_push_github",
    "_update_chrome",
    "_upload_to_alist",
    "_init_venv_and_requirements",
    "check_first_run",
    "first_run",  # 会自动同步（非桌面专用），见下方白名单覆盖
}
EXCLUDED_MODULES.discard("first_run")

PACKAGES = ["settings", "lanzou"]
RESOURCE_DIRS = ["utils/reference_data"]
ROOT_DATA_FILES = ["config.example.toml"]


def _top_level_imports(path: Path) -> set[str]:
    try:
        tree = ast.parse(path.read_text(encoding="utf-8"), filename=str(path))
    except SyntaxError:
        return set()
    mods: set[str] = set()
    for node in tree.body:  # 只扫模块顶层 import，避免函数内 PC-only 导入误报
        if isinstance(node, ast.Import):
            for alias in node.names:
                mods.add(alias.name.split(".")[0])
        elif isinstance(node, ast.ImportFrom) and node.module:
            mods.add(node.module.split(".")[0])
    return mods


def _local_modules() -> set[str]:
    mods: set[str] = set()
    for p in REPO_ROOT.glob("*.py"):
        name = p.stem
        if name.startswith("test_") or name.startswith("_") and name not in EXCLUDED_MODULES:
            continue
        if name in EXCLUDED_MODULES:
            continue
        mods.add(name)
    for pkg in PACKAGES:
        if (REPO_ROOT / pkg / "__init__.py").is_file():
            mods.add(pkg)
    return mods


def _collect_closure(local_mods: set[str]) -> set[str]:
    """从业务根模块 + 移动端适配层顶层 import 出发，按顶层 import 收集闭包。"""
    # bootstrap/runtime 为了注入顺序把业务 import 放在函数内，因此显式列出业务根模块
    business_roots = {"djc_helper", "config", "main_def", "activity_switches", "config_defaults", "config_qr"}
    visited: set[str] = set()
    queue: list[Path] = [REPO_ROOT / f"{m}.py" for m in business_roots if m in local_mods]
    for path in (PYTHON_APP / "main.py", *list((PYTHON_APP / "mobile_adapter").glob("*.py"))):
        for mod in _top_level_imports(path):
            if mod in local_mods and mod not in visited:
                visited.add(mod)
                py = REPO_ROOT / f"{mod}.py"
                if py.is_file():
                    queue.append(py)
                else:
                    pkg_init = REPO_ROOT / mod / "__init__.py"
                    if pkg_init.is_file():
                        queue.append(pkg_init)
    while queue:
        path = queue.pop()
        for mod in _top_level_imports(path):
            if mod in local_mods and mod not in visited:
                visited.add(mod)
                py = REPO_ROOT / f"{mod}.py"
                if py.is_file():
                    queue.append(py)
                else:
                    pkg_init = REPO_ROOT / mod / "__init__.py"
                    if pkg_init.is_file():
                        queue.append(pkg_init)
    return visited | business_roots


def _clean_config_template() -> str:
    text = (REPO_ROOT / "config.example.toml").read_text(encoding="utf-8")
    marker = "[[account_configs]]"
    if marker not in text:
        raise RuntimeError("config.example.toml 未找到 [[account_configs]]，无法清洗模板")
    head = text.split(marker)[0].rstrip() + "\n"
    return head + "\n# 移动端首启模板：请通过配置界面添加真实账号\n"


def main() -> int:
    if CORE_DIR.exists():
        shutil.rmtree(CORE_DIR)
    CORE_DIR.mkdir(parents=True)

    local_mods = _local_modules()
    closure = _collect_closure(local_mods)
    print(f"核心闭包共 {len(closure)} 个本地模块")

    for mod in sorted(closure):
        py = REPO_ROOT / f"{mod}.py"
        if py.is_file():
            shutil.copy2(py, CORE_DIR / py.name)
        else:
            shutil.copytree(REPO_ROOT / mod, CORE_DIR / mod, ignore=shutil.ignore_patterns("__pycache__"))

    for pkg in PACKAGES:
        if pkg in closure:
            continue
        src = REPO_ROOT / pkg
        if src.is_dir():
            shutil.copytree(src, CORE_DIR / pkg, ignore=shutil.ignore_patterns("__pycache__"))

    for rel in RESOURCE_DIRS:
        src = REPO_ROOT / rel
        if src.is_dir():
            dst = CORE_DIR / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(src, dst, ignore=shutil.ignore_patterns("__pycache__"))

    (CORE_DIR / "config.mobile.template.toml").write_text(_clean_config_template(), encoding="utf-8")

    # 自检：所有同步后的 .py 顶层 import 中，本地模块必须都在 _core 或移动端适配层内
    mobile_mods = {"mobile_adapter", "main"}
    all_available = closure | mobile_mods | set(PACKAGES)
    missing: set[str] = set()
    for path in CORE_DIR.rglob("*.py"):
        for mod in _top_level_imports(path):
            if mod in local_mods and mod not in all_available:
                missing.add(f"{path.relative_to(CORE_DIR)} -> {mod}")
    if missing:
        print("闭包自检失败，缺失模块：", file=sys.stderr)
        for item in sorted(missing):
            print("  " + item, file=sys.stderr)
        return 1
    print("闭包自检通过")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

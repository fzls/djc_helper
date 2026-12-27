"""解析 Android release 签名配置，输出 KEY=VALUE 行供构建脚本导出为环境变量。

优先级：
1. 环境变量 ANDROID_KEYSTORE_PATH / ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS / ANDROID_KEY_PASSWORD（全部非空）
2. mobile_app/flutter/android/key.properties（本地覆盖文件）
3. 后台仓库 android_signing/key.properties（唯一保存地）：
   - 环境变量 DJC_HELPER_BACKEND_DIR（仓库根目录或 android_signing 目录均可）
   - 主仓库同级目录 ../djc_helper_backend
   - worktree 对应的主仓库同级目录 ../djc_helper_backend（通过 git --git-common-dir 推断）
"""

from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

KEYS = ("storeFile", "storePassword", "keyAlias", "keyPassword")
ENV_NAMES = {
    "storeFile": "ANDROID_KEYSTORE_PATH",
    "storePassword": "ANDROID_KEYSTORE_PASSWORD",
    "keyAlias": "ANDROID_KEY_ALIAS",
    "keyPassword": "ANDROID_KEY_PASSWORD",
}


def read_properties(path: Path) -> dict[str, str]:
    props: dict[str, str] = {}
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or line.startswith("!"):
            continue
        if "=" in line:
            key, value = line.split("=", 1)
        elif ":" in line:
            key, value = line.split(":", 1)
        else:
            continue
        props[key.strip()] = value.strip()
    return props


def _from_properties(prop_file: Path, base_dir: Path) -> dict[str, str] | None:
    if not prop_file.is_file():
        return None
    props = read_properties(prop_file)
    values: dict[str, str] = {}
    for key in KEYS:
        value = props.get(key, "")
        if not value:
            return None
        values[key] = value

    store = Path(values["storeFile"])
    if not store.is_absolute():
        store = (base_dir / store).resolve()
    if not store.is_file():
        print(f"[resolve_signing] 警告: 签名文件不存在: {store}", file=sys.stderr)
        return None
    values["storeFile"] = str(store)
    return values


def _backend_signing_dirs(repo_root: Path) -> list[Path]:
    candidates: list[Path] = []
    env_dir = os.environ.get("DJC_HELPER_BACKEND_DIR", "").strip()
    if env_dir:
        p = Path(env_dir).expanduser().resolve()
        candidates.append(p / "android_signing" if (p / "android_signing").is_dir() else p)

    # 主仓库同级目录（正常 checkout）
    candidates.append(repo_root.parent / "djc_helper_backend" / "android_signing")

    # worktree 场景：通过 git 公共目录回溯主仓库位置
    try:
        out = subprocess.run(
            ["git", "-C", str(repo_root), "rev-parse", "--path-format=absolute", "--git-common-dir"],
            capture_output=True,
            text=True,
            check=True,
        ).stdout.strip()
        if out:
            main_repo_root = Path(out).resolve().parent
            candidates.append(main_repo_root.parent / "djc_helper_backend" / "android_signing")
    except Exception:
        pass

    unique: list[Path] = []
    seen = set()
    for candidate in candidates:
        key = str(candidate)
        if key not in seen:
            seen.add(key)
            unique.append(candidate)
    return unique


def resolve() -> dict[str, str] | None:
    env_values = {key: os.environ.get(env_name, "").strip() for key, env_name in ENV_NAMES.items()}
    if all(env_values.values()):
        store = Path(env_values["storeFile"])
        if not store.is_absolute():
            store = (Path.cwd() / store).resolve()
        env_values["storeFile"] = str(store)
        return env_values
    if any(env_values.values()):
        print("[resolve_signing] 环境变量只配置了部分签名项，将忽略它们并继续查找 key.properties", file=sys.stderr)

    repo_root = Path(__file__).resolve().parents[2]
    local_prop = repo_root / "mobile_app" / "flutter" / "android" / "key.properties"
    values = _from_properties(local_prop, local_prop.parent)
    if values:
        return values

    tried: list[str] = []
    for signing_dir in _backend_signing_dirs(repo_root):
        tried.append(str(signing_dir))
        values = _from_properties(signing_dir / "key.properties", signing_dir)
        if values:
            return values

    print("[resolve_signing] 未找到可用的 Android release 签名配置。", file=sys.stderr)
    print("[resolve_signing] 查找过的位置：", file=sys.stderr)
    for item in tried:
        print(f"  - {item}", file=sys.stderr)
    print(
        "[resolve_signing] 请设置 DJC_HELPER_BACKEND_DIR 指向 djc_helper_backend 仓库，"
        "或在后台仓库 android_signing/ 放置 djc_helper_release.jks + key.properties，"
        "或配置 4 个 ANDROID_KEYSTORE_* 环境变量。",
        file=sys.stderr,
    )
    return None


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(newline="\n")
    values = resolve()
    if not values:
        return 1
    for key in KEYS:
        print(f"{ENV_NAMES[key]}={values[key]}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

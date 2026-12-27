#!/usr/bin/env bash
# 在 macOS + iOS Simulator 上运行集成冒烟测试（integration_test/app_smoke_test.dart）。
# 仅支持在安装了 Xcode 与 iOS Simulator 的 macOS 上运行。
set -euo pipefail

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ios_smoke_test.sh 仅支持在 macOS 上运行" >&2
  exit 1
fi

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MOBILE_APP="$REPO_ROOT/mobile_app"
PYTHON_APP="$MOBILE_APP/python"
FLUTTER_APP="$MOBILE_APP/flutter"
IOS_BUNDLE_ID="com.djchelper.djcHelperMobile"

PYTHON_BIN="${PYTHON_BIN:-}"
if [ -z "$PYTHON_BIN" ]; then
  if command -v python3 >/dev/null 2>&1; then
    PYTHON_BIN="python3"
  else
    PYTHON_BIN="python"
  fi
fi

# 1. 同步核心源码 + 资源 + 清洗后的首启模板 + 闭包自检
"$PYTHON_BIN" "$MOBILE_APP/build/sync_core.py"
mkdir -p "$FLUTTER_APP/assets"
cp "$PYTHON_APP/_core/config.mobile.template.toml" "$FLUTTER_APP/assets/config.mobile.template.toml"

# 2. serious_python 打包（iOS 独立 staging 目录）
cd "$FLUTTER_APP"
export SERIOUS_PYTHON_VERSION=3.12
export SERIOUS_PYTHON_BUNDLE_ID="$IOS_BUNDLE_ID"
export SERIOUS_PYTHON_SITE_PACKAGES="$(pwd)/build/site-packages-ios"
export SERIOUS_PYTHON_APP="$(pwd)/build/serious_app_ios"
FLET_CACHE="${FLET_CACHE_DIR:-$HOME/.flet/cache}"
if [ -d "$FLET_CACHE/python-build/v3.12.16" ] && [ -d "$FLET_CACHE/dart-bridge/v1.12.0" ]; then
  export SERIOUS_PYTHON_BUILD_DIST="$FLET_CACHE/python-build/v3.12.16"
  export SERIOUS_PYTHON_DART_BRIDGE_DIST="$FLET_CACHE/dart-bridge/v1.12.0"
fi

flutter pub get
dart run serious_python:main package ../python -p iOS \
  --exclude .venv_mobile --exclude _p0_test_data \
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ \
  -r -r -r ../python/requirements_mobile.txt

# 3. 选择并启动一个可用的 iPhone 模拟器
DEVICE_ID="${IOS_SIMULATOR_UDID:-}"
if [ -z "$DEVICE_ID" ]; then
  DEVICE_ID="$(xcrun simctl list devices available -j | "$PYTHON_BIN" -c '
import json
import sys

data = json.load(sys.stdin)
preferred = ["iPhone 16", "iPhone 16 Pro", "iPhone 15", "iPhone 17", "iPhone 17 Pro"]
candidates = []
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for dev in devices:
        if dev.get("isAvailable") and str(dev.get("name", "")).startswith("iPhone"):
            candidates.append(dev)
for name in preferred:
    for dev in candidates:
        if dev.get("name") == name:
            print(dev["udid"])
            sys.exit(0)
if candidates:
    print(candidates[0]["udid"])
')"
fi
if [ -z "$DEVICE_ID" ]; then
  echo "未找到可用的 iPhone 模拟器" >&2
  xcrun simctl list devices available >&2
  exit 1
fi

echo "使用 iOS 模拟器: $DEVICE_ID"
xcrun simctl boot "$DEVICE_ID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$DEVICE_ID" -b

flutter test integration_test/app_smoke_test.dart -d "$DEVICE_ID"

#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MOBILE_APP="$REPO_ROOT/mobile_app"
PYTHON_APP="$MOBILE_APP/python"
FLUTTER_APP="$MOBILE_APP/flutter"

# 1. 同步核心源码 + 资源 + 清洗后的首启模板 + 闭包自检
python "$MOBILE_APP/build/sync_core.py"

mkdir -p "$FLUTTER_APP/assets"
cp "$PYTHON_APP/_core/config.mobile.template.toml" "$FLUTTER_APP/assets/config.mobile.template.toml"

# 2. serious_python 打包（版本变量必须同时作用于 package 与 flutter build）
cd "$FLUTTER_APP"
export SERIOUS_PYTHON_VERSION=3.12
export SERIOUS_PYTHON_SITE_PACKAGES="$(pwd -W)/build/site-packages"
# 独立 staging 目录，避免与 Gradle 的 build/app 模块输出混在一起
export SERIOUS_PYTHON_APP="$(pwd -W)/build/serious_app"

# 若本地已有 flet 缓存的 Python 发行包，则直接复用，避免访问 GitHub 下载超时
FLET_CACHE="${FLET_CACHE_DIR:-$HOME/.flet/cache}"
if [ -d "$FLET_CACHE/python-build/v3.12.16" ] && [ -d "$FLET_CACHE/dart-bridge/v1.12.0" ]; then
  export SERIOUS_PYTHON_BUILD_DIST="$FLET_CACHE/python-build/v3.12.16"
  export SERIOUS_PYTHON_DART_BRIDGE_DIST="$FLET_CACHE/dart-bridge/v1.12.0"
fi

# --exclude 路径相对 python 应用目录（即 ../python），不是相对 flutter 目录
dart run serious_python:main package ../python -p Android \
  --exclude .venv_mobile --exclude _p0_test_data \
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ \
  -r -r -r ../python/requirements_mobile.txt

# 3. 构建 APK
flutter build apk --debug

echo "APK 已生成: $FLUTTER_APP/build/app/outputs/flutter-apk/app-debug.apk"

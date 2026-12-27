#!/usr/bin/env bash
# 在 macOS + Xcode 环境下构建 iOS 版本（本脚本无法在 Windows 上运行）。
# 用法：
#   bash mobile_app/build/build_ios.sh                  # 构建未签名 debug 产物（flutter build ios --debug --no-codesign）
#   bash mobile_app/build/build_ios.sh --unsigned-ipa   # 构建未签名 release ipa（供 AltStore/SideStore 等自签名侧载，见 .github/workflows/ios_unsigned_build.yml）
#   bash mobile_app/build/build_ios.sh --ipa            # 构建 release ipa（需提前在 Xcode 配置好签名）
set -euo pipefail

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

# 版本号与 version.py 的 now_version 对齐（与 App 内更新检查使用的版本一致）
VERSION_LINE="$("$PYTHON_BIN" "$MOBILE_APP/build/get_app_version.py")"
read -r APP_VERSION APP_BUILD_NUMBER <<<"$VERSION_LINE"
if [ -z "${APP_VERSION:-}" ] || [ -z "${APP_BUILD_NUMBER:-}" ]; then
  echo "解析 version.py 版本号失败: $VERSION_LINE" >&2
  exit 1
fi
echo "iOS 构建版本：version=$APP_VERSION buildNumber=$APP_BUILD_NUMBER"

# 2. serious_python 打包（版本与 bundle id 必须同时作用于 package 与 flutter build）
cd "$FLUTTER_APP"
export SERIOUS_PYTHON_VERSION=3.12
export SERIOUS_PYTHON_BUNDLE_ID="$IOS_BUNDLE_ID"
export SERIOUS_PYTHON_SITE_PACKAGES="$(pwd)/build/site-packages-ios"
export SERIOUS_PYTHON_APP="$(pwd)/build/serious_app_ios"

# 若本地已有 flet 缓存的 Python 发行包，则直接复用，避免访问 GitHub 下载超时
FLET_CACHE="${FLET_CACHE_DIR:-$HOME/.flet/cache}"
if [ -d "$FLET_CACHE/python-build/v3.12.16" ] && [ -d "$FLET_CACHE/dart-bridge/v1.12.0" ]; then
  export SERIOUS_PYTHON_BUILD_DIST="$FLET_CACHE/python-build/v3.12.16"
  export SERIOUS_PYTHON_DART_BRIDGE_DIST="$FLET_CACHE/dart-bridge/v1.12.0"
fi

flutter pub get
# --exclude 路径相对 python 应用目录（即 ../python），不是相对 flutter 目录
dart run serious_python:main package ../python -p iOS \
  --exclude .venv_mobile --exclude _p0_test_data \
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ \
  -r -r -r ../python/requirements_mobile.txt

# 3. 构建 iOS（需先在 macOS 上执行过 pod install / SPM 依赖解析，并在 Xcode 配置签名）
if [ "${1:-}" = "--ipa" ]; then
  flutter build ipa --release --build-name "$APP_VERSION" --build-number "$APP_BUILD_NUMBER"
  echo "IPA 已生成: $FLUTTER_APP/build/ios/ipa/"
elif [ "${1:-}" = "--unsigned-ipa" ]; then
  # 未签名 release 构建，手动打包为 ipa，供 AltStore/SideStore 使用 Apple ID 重签名后侧载
  flutter build ios --release --no-codesign --build-name "$APP_VERSION" --build-number "$APP_BUILD_NUMBER"
  IPA_DIR="$FLUTTER_APP/build/ios/ipa_unsigned"
  rm -rf "$IPA_DIR"
  mkdir -p "$IPA_DIR/Payload"
  cp -R "$FLUTTER_APP/build/ios/iphoneos/Runner.app" "$IPA_DIR/Payload/"
  (cd "$IPA_DIR" && zip -qr djc_helper_mobile_unsigned.ipa Payload)
  echo "未签名 IPA 已生成: $IPA_DIR/djc_helper_mobile_unsigned.ipa"
else
  flutter build ios --debug --no-codesign --build-name "$APP_VERSION" --build-number "$APP_BUILD_NUMBER"
  echo "iOS 产物已生成: $FLUTTER_APP/build/ios/iphoneos/Runner.app"
fi

#!/usr/bin/env bash
# 构建 Android 版本。
# 用法：
#   bash mobile_app/build/build_android.sh            # 构建 debug APK（本地开发/冒烟测试，默认）
#   bash mobile_app/build/build_android.sh --debug    # 同上
#   bash mobile_app/build/build_android.sh --debug-release-sign  # debug 包但使用 release 签名（覆盖安装保留数据，且可 run-as/推送 pending_tasks.json 调试）
#   bash mobile_app/build/build_android.sh --release  # 构建正式 release APK（仅 arm64-v8a，需要 release 签名配置）
# 产物：
#   debug:   mobile_app/flutter/build/app/outputs/flutter-apk/app-debug.apk
#   release: mobile_app/flutter/build/app/outputs/flutter-apk/djc_helper_mobile.apk（固定名，GitHub Release 自动更新使用）
#            mobile_app/flutter/build/app/outputs/flutter-apk/DNF蚊子腿小助手_Android_v{version}_by风之凌殇.apk（alist 命名约定）
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MOBILE_APP="$REPO_ROOT/mobile_app"
PYTHON_APP="$MOBILE_APP/python"
FLUTTER_APP="$MOBILE_APP/flutter"

MODE="debug"
DEBUG_RELEASE_SIGN=0
for arg in "$@"; do
  case "$arg" in
    --debug)
      MODE="debug"
      ;;
    --debug-release-sign)
      MODE="debug"
      DEBUG_RELEASE_SIGN=1
      ;;
    --debuggable-release)
      # release AOT 构建 + release 签名，仅打开 android:debuggable 便于复现 release 专属问题
      MODE="release"
      export DJC_RELEASE_DEBUGGABLE=1
      ;;
    --release)
      MODE="release"
      ;;
    -h | --help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *)
      echo "未知参数: $arg（支持 --debug / --debug-release-sign / --release）" >&2
      exit 1
      ;;
  esac
done

# 定位 python（Linux/macOS 一般为 python3；Windows Git Bash 的 python3 可能是商店 stub，需实际运行探测）
PYTHON_BIN="${PYTHON_BIN:-}"
if [ -z "$PYTHON_BIN" ]; then
  for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1 && "$cand" -c 'import sys' >/dev/null 2>&1; then
      PYTHON_BIN="$cand"
      break
    fi
  done
fi
if [ -z "$PYTHON_BIN" ]; then
  echo "未找到可用的 Python 解释器（尝试 python3 / python 均失败）" >&2
  exit 1
fi

# 若 PATH 中没有 flutter，尝试从 android/local.properties 的 flutter.sdk 定位（方便未配置 PATH 的本地环境）
if ! command -v flutter >/dev/null 2>&1; then
  RAW_FLUTTER_SDK="$(sed -n 's/^flutter\.sdk=//p' "$FLUTTER_APP/android/local.properties" 2>/dev/null | head -1 | tr -d '\r')"
  if [ -n "$RAW_FLUTTER_SDK" ]; then
    if command -v cygpath >/dev/null 2>&1; then
      RAW_FLUTTER_SDK="$(cygpath -u "$RAW_FLUTTER_SDK")"
    fi
    if [ -x "$RAW_FLUTTER_SDK/bin/flutter" ]; then
      export PATH="$RAW_FLUTTER_SDK/bin:$PATH"
    fi
  fi
fi
if ! command -v flutter >/dev/null 2>&1; then
  echo "未找到 flutter，请先安装 Flutter 并将其 bin 目录加入 PATH" >&2
  exit 1
fi

if [ "$MODE" = "release" ] || [ "$DEBUG_RELEASE_SIGN" = "1" ]; then
  # 解析 release 签名：环境变量 / mobile_app/flutter/android/key.properties / 后台仓库 android_signing/
  if ! SIGNING_ENV="$("$PYTHON_BIN" "$MOBILE_APP/build/resolve_android_signing.py" | tr -d '\r')"; then
    exit 1
  fi
  while IFS='=' read -r SIGN_KEY SIGN_VALUE; do
    if [ -n "$SIGN_KEY" ]; then
      export "$SIGN_KEY=$SIGN_VALUE"
    fi
  done <<<"$SIGNING_ENV"
  if [ "$DEBUG_RELEASE_SIGN" = "1" ]; then
    export DJC_DEBUG_USE_RELEASE_SIGNING=1
  fi
fi

# 1. 同步核心源码 + 资源 + 清洗后的首启模板 + 闭包自检
"$PYTHON_BIN" "$MOBILE_APP/build/sync_core.py"

mkdir -p "$FLUTTER_APP/assets"
cp "$PYTHON_APP/_core/config.mobile.template.toml" "$FLUTTER_APP/assets/config.mobile.template.toml"

# 2. serious_python 打包（版本变量必须同时作用于 package 与 flutter build）
cd "$FLUTTER_APP"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) FLUTTER_APP_ABS="$(pwd -W)" ;;
  *) FLUTTER_APP_ABS="$(pwd)" ;;
esac
export SERIOUS_PYTHON_VERSION=3.12
export SERIOUS_PYTHON_SITE_PACKAGES="$FLUTTER_APP_ABS/build/site-packages"
# 独立 staging 目录，避免与 Gradle 的 build/app 模块输出混在一起
export SERIOUS_PYTHON_APP="$FLUTTER_APP_ABS/build/serious_app"

# 若本地已有 flet 缓存的 Python 发行包，则直接复用，避免访问 GitHub 下载超时
FLET_CACHE="${FLET_CACHE_DIR:-$HOME/.flet/cache}"
if [ -d "$FLET_CACHE/python-build/v3.12.16" ] && [ -d "$FLET_CACHE/dart-bridge/v1.12.0" ]; then
  export SERIOUS_PYTHON_BUILD_DIST="$FLET_CACHE/python-build/v3.12.16"
  export SERIOUS_PYTHON_DART_BRIDGE_DIST="$FLET_CACHE/dart-bridge/v1.12.0"
fi

flutter pub get
# --exclude 路径相对 python 应用目录（即 ../python），不是相对 flutter 目录
dart run serious_python:main package ../python -p Android \
  --exclude .venv_mobile --exclude _p0_test_data \
  --exclude mobile_adapter/__pycache__ --exclude _core/__pycache__ \
  -r -r -r ../python/requirements_mobile.txt

# 3. 构建 APK
if [ "$MODE" = "release" ]; then
  # 版本号与 version.py 的 now_version 对齐（App 内更新检查比较的就是 now_version）
  VERSION_LINE="$("$PYTHON_BIN" "$MOBILE_APP/build/get_app_version.py")"
  read -r APP_VERSION APP_BUILD_NUMBER <<<"$VERSION_LINE"
  if [ -z "${APP_VERSION:-}" ] || [ -z "${APP_BUILD_NUMBER:-}" ]; then
    echo "解析 version.py 版本号失败: $VERSION_LINE" >&2
    exit 1
  fi

  echo "构建 Android release APK：version=$APP_VERSION buildNumber=$APP_BUILD_NUMBER (仅 arm64-v8a)"
  flutter build apk --release \
    --target-platform android-arm64 \
    --build-name "$APP_VERSION" \
    --build-number "$APP_BUILD_NUMBER"

  OUT_DIR="$FLUTTER_APP/build/app/outputs/flutter-apk"
  if [ "${DJC_RELEASE_DEBUGGABLE:-0}" = "1" ]; then
    cp "$OUT_DIR/app-release.apk" "$OUT_DIR/djc_helper_mobile_debuggable.apk"
    echo "debuggable release APK 已生成（仅供本地排障，勿分发）: $OUT_DIR/djc_helper_mobile_debuggable.apk"
    exit 0
  fi
  cp "$OUT_DIR/app-release.apk" "$OUT_DIR/djc_helper_mobile.apk"
  cp "$OUT_DIR/app-release.apk" "$OUT_DIR/DNF蚊子腿小助手_Android_v${APP_VERSION}_by风之凌殇.apk"
  echo "release APK 已生成: $OUT_DIR/djc_helper_mobile.apk"
  echo "alist 命名副本: $OUT_DIR/DNF蚊子腿小助手_Android_v${APP_VERSION}_by风之凌殇.apk"
else
  if [ "$DEBUG_RELEASE_SIGN" = "1" ]; then
    # --debug-release-sign：同签名 debug 覆盖 release，版本号须与 version.py 对齐避免降级
    VERSION_LINE="$("$PYTHON_BIN" "$MOBILE_APP/build/get_app_version.py")"
    read -r APP_VERSION APP_BUILD_NUMBER <<<"$VERSION_LINE"
    echo "构建 Android debug APK（release 签名）：version=$APP_VERSION buildNumber=$APP_BUILD_NUMBER"
    flutter build apk --debug \
      --build-name "$APP_VERSION" \
      --build-number "$APP_BUILD_NUMBER"
  else
    # 纯 --debug：使用默认版本号，保证与 flutter test integration_test 构建的测试 APK（versionCode 1）一致，
    # 否则 CI 冒烟预装高版本后再装测试包会触发 INSTALL_FAILED_VERSION_DOWNGRADE
    echo "构建 Android debug APK：默认版本号（pubspec version）"
    flutter build apk --debug
  fi
  echo "debug APK 已生成: $FLUTTER_APP/build/app/outputs/flutter-apk/app-debug.apk"
fi

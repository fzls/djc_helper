#!/usr/bin/env bash
# 在已启动的 Android 模拟器/真机上运行集成冒烟测试（integration_test/app_smoke_test.dart）。
# 前置：已执行 bash mobile_app/build/build_android.sh --debug 准备好 serious_python 资源与依赖。
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MOBILE_APP="$REPO_ROOT/mobile_app"
FLUTTER_APP="$MOBILE_APP/flutter"

if ! command -v adb >/dev/null 2>&1; then
  if [ -n "${ANDROID_HOME:-}" ] && [ -x "$ANDROID_HOME/platform-tools/adb" ]; then
    export PATH="$ANDROID_HOME/platform-tools:$PATH"
  elif [ -n "${ANDROID_SDK_ROOT:-}" ] && [ -x "$ANDROID_SDK_ROOT/platform-tools/adb" ]; then
    export PATH="$ANDROID_SDK_ROOT/platform-tools:$PATH"
  fi
fi
if ! command -v adb >/dev/null 2>&1; then
  echo "未找到 adb，请确认 Android SDK platform-tools 已安装并加入 PATH" >&2
  exit 1
fi

DEVICE="${ANDROID_SERIAL:-}"
if [ -z "$DEVICE" ]; then
  DEVICE="$(adb devices | awk 'NR>1 && $2=="device" {print $1; exit}')"
fi
if [ -z "$DEVICE" ]; then
  echo "未找到在线的 Android 模拟器/设备" >&2
  adb devices >&2
  exit 1
fi
echo "使用 Android 设备: $DEVICE"

cd "$FLUTTER_APP"
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) FLUTTER_APP_ABS="$(pwd -W)" ;;
  *) FLUTTER_APP_ABS="$(pwd)" ;;
esac
export SERIOUS_PYTHON_VERSION=3.12
export SERIOUS_PYTHON_SITE_PACKAGES="$FLUTTER_APP_ABS/build/site-packages"
export SERIOUS_PYTHON_APP="$FLUTTER_APP_ABS/build/serious_app"
FLET_CACHE="${FLET_CACHE_DIR:-$HOME/.flet/cache}"
if [ -d "$FLET_CACHE/python-build/v3.12.16" ] && [ -d "$FLET_CACHE/dart-bridge/v1.12.0" ]; then
  export SERIOUS_PYTHON_BUILD_DIST="$FLET_CACHE/python-build/v3.12.16"
  export SERIOUS_PYTHON_DART_BRIDGE_DIST="$FLET_CACHE/dart-bridge/v1.12.0"
fi

# 提前安装 debug APK 并授予通知权限（减少首次运行时系统权限弹窗干扰；失败不影响后续测试）
APK="$FLUTTER_APP/build/app/outputs/flutter-apk/app-debug.apk"
if [ -f "$APK" ]; then
  adb -s "$DEVICE" install -r "$APK" >/dev/null 2>&1 || true
  adb -s "$DEVICE" shell pm grant com.djchelper.djc_helper_mobile android.permission.POST_NOTIFICATIONS >/dev/null 2>&1 || true
fi

flutter test integration_test/app_smoke_test.dart -d "$DEVICE" || TEST_RC=$?

# 测试失败时转储运行期日志，便于 CI 上诊断 Python 就绪/桥接问题
if [ "${TEST_RC:-0}" != "0" ]; then
  echo "=== smoke test failed, dumping device diagnostics ==="
  echo "--- APK assets (app.zip/libpython) ---"
  unzip -l "$APK" 2>/dev/null | grep -E "assets/app.zip|libpython" || true
  echo "--- logcat (flutter/serious/python/crash) ---"
  adb -s "$DEVICE" logcat -d -t 3000 2>/dev/null | grep -E "I/flutter|SeriousPython|libpython|AndroidRuntime|FATAL EXCEPTION|DjcNative" | tail -100 || true
  exit 1
fi

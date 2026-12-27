#!/usr/bin/env bash
# 生成 Android release 签名 keystore（只需执行一次，务必备份生成目录与密码）。
# 用法: bash mobile_app/build/generate_android_keystore.sh [输出目录]
# 输出目录默认 ~/djc_helper_android_signing，包含：
#   djc_helper_release.jks  —— release 签名密钥（绝不能提交到 git 或外传）
#   key.properties          —— 供 android/app/build.gradle.kts 读取；可复制到 mobile_app/flutter/android/key.properties
# 也支持通过环境变量 ANDROID_KEYSTORE_PASSWORD / ANDROID_KEY_ALIAS 指定密码与别名。
set -euo pipefail

OUT_DIR="${1:-$HOME/djc_helper_android_signing}"
KEYSTORE="$OUT_DIR/djc_helper_release.jks"
ALIAS="${ANDROID_KEY_ALIAS:-djc_helper}"

mkdir -p "$OUT_DIR"
if [ -f "$KEYSTORE" ]; then
  echo "keystore 已存在：$KEYSTORE" >&2
  echo "如确认要重新生成，请先手动备份并删除该文件（更换密钥会导致已安装旧版本无法覆盖升级）。" >&2
  exit 1
fi

PYTHON_BIN="${PYTHON_BIN:-}"
if [ -z "$PYTHON_BIN" ]; then
  if command -v python3 >/dev/null 2>&1; then PYTHON_BIN="python3"; else PYTHON_BIN="python"; fi
fi
PASSWORD="${ANDROID_KEYSTORE_PASSWORD:-$("$PYTHON_BIN" -c 'import secrets; print(secrets.token_urlsafe(18))')}"

keytool -genkeypair -v \
  -keystore "$KEYSTORE" \
  -alias "$ALIAS" \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -storepass "$PASSWORD" -keypass "$PASSWORD" \
  -dname "CN=djc_helper, OU=djc_helper, O=djc_helper, L=Unknown, ST=Unknown, C=CN"

# Git Bash/Cygwin 下把 /c/... 转为 Windows 可识别的 C:/...（Java properties 中反斜杠需转义，正斜杠最稳妥）
STOREFILE_FOR_PROPS="$KEYSTORE"
if command -v cygpath >/dev/null 2>&1; then
  STOREFILE_FOR_PROPS="$(cygpath -m "$KEYSTORE")"
fi

cat > "$OUT_DIR/key.properties" <<EOF
storeFile=$STOREFILE_FOR_PROPS
storePassword=$PASSWORD
keyAlias=$ALIAS
keyPassword=$PASSWORD
EOF

echo
echo "已生成 keystore：$KEYSTORE"
echo "已生成 key.properties：$OUT_DIR/key.properties"
echo
echo "本地构建：把 $OUT_DIR/key.properties 复制到 mobile_app/flutter/android/key.properties（gitignored），或设置环境变量："
echo "  ANDROID_KEYSTORE_PATH=$STOREFILE_FOR_PROPS"
echo "  ANDROID_KEYSTORE_PASSWORD=$PASSWORD"
echo "  ANDROID_KEY_ALIAS=$ALIAS"
echo "  ANDROID_KEY_PASSWORD=$PASSWORD"
echo
echo "GitHub Actions secrets（仓库 Settings → Secrets and variables → Actions）："
echo "  ANDROID_KEYSTORE_BASE64 = $(base64 < "$KEYSTORE" | tr -d '\n')"
echo "  ANDROID_KEYSTORE_PASSWORD = $PASSWORD"
echo "  ANDROID_KEY_ALIAS = $ALIAS"
echo "  ANDROID_KEY_PASSWORD = $PASSWORD"
echo
echo "请立即将 $OUT_DIR 备份到安全位置（丢失密钥后将无法为同一应用发布可覆盖升级的新版本）。"

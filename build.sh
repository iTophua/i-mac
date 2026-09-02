#!/bin/bash
# iMac 构建 + 稳定签名脚本
# 为什么需要：Debug 默认临时签名（adhoc），每次构建指纹变化，系统 TCC 会把
# 新构建当成陌生 app 导致辅助功能/屏幕录制授权失效。用固定证书重签后，
# 授权一次永久有效。
#
# 证书策略（按序尝试，取第一个可用的）：
#   1. Apple Development 证书（正规身份）
#   2. iMac Local Signing（本地自签证书，.certs/ 内可重建）
#
# 本地自签证书说明：Apple 证书钥匙串 ACL 失效时（报 errSecInternalComponent）的
# 兜底方案，签名身份同样稳定。重建方法：
#   cd .certs
#   openssl req -x509 -newkey rsa:2048 -keyout imac_local.key -out imac_local.crt \
#     -days 3650 -nodes -subj "/CN=iMac Local Signing/O=iMac Personal" \
#     -addext "keyUsage=digitalSignature" -addext "extendedKeyUsage=codeSigning"
#   openssl pkcs12 -export -legacy -out imac_local.p12 -inkey imac_local.key \
#     -in imac_local.crt -password pass:imac-local
#   security import imac_local.p12 -k ~/Library/Keychains/login.keychain-db \
#     -P imac-local -T /usr/bin/codesign
#   security add-trusted-cert -p codeSign imac_local.crt

set -e
cd "$(dirname "$0")"

APPLE_IDENTITY="Apple Development: godlith@126.com (5J25TCL9RY)"
LOCAL_IDENTITY="iMac Local Signing"

echo "==> 构建…"
xcodebuild -project iMac.xcodeproj -scheme iMac -configuration Debug build -quiet

APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/iMac-*/Build/Products/Debug/iMac.app | head -1)
if [ -z "$APP" ]; then
    echo "❌ 未找到构建产物"
    exit 1
fi

echo "==> 稳定签名…"
if codesign --force --sign "$APPLE_IDENTITY" "$APP" 2>/dev/null; then
    echo "    使用 Apple 开发证书"
else
    codesign --force --sign "$LOCAL_IDENTITY" "$APP"
    echo "    使用本地自签证书（Apple 证书不可用：errSecInternalComponent）"
fi
codesign --verify "$APP"

echo "==> 完成: $APP"
if pgrep -x iMac >/dev/null; then
    pkill -x iMac
    sleep 1
fi
open "$APP"
echo "✅ 已启动（签名身份固定，授权不会随构建丢失）"

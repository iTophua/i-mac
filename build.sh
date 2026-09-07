#!/bin/bash
# iMac 构建 + 稳定签名脚本
# 为什么需要：TCC（屏幕录制/辅助功能授权）按"指定要求"（签名身份的
# certificate root 哈希）识别 app，身份一变授权即失效。
#
# 证书策略（唯一，不再按序尝试）：
#   iMac Local Signing（本地自签证书，.certs/ 内可重建）
#
# 历史教训：曾按序尝试 Apple Development → 本地证书。Apple 证书在 CLI 下
# 有钥匙串 ACL 问题（errSecInternalComponent）时好时坏，两种身份交替
# 出现 → TCC 每次都当陌生 app → 每次构建都要重新授权。
# 现已在 project.yml 钉死 CODE_SIGN_IDENTITY（Manual + 本地证书），
# Xcode/裸 xcodebuild/build.sh 三条路径签名一致；本脚本的重签仅兜底校验。
# 注意：若重建过证书（哈希变了），需重新授权一次，之后继续持久。
#
# 本地自签证书重建方法（仅证书丢失时，重建 = 换身份 = 需重新授权一次）：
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

LOCAL_IDENTITY="iMac Local Signing"

echo "==> 构建…"
xcodebuild -project iMac.xcodeproj -scheme iMac -configuration Debug build -quiet

APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/iMac-*/Build/Products/Debug/iMac.app | head -1)
if [ -z "$APP" ]; then
    echo "❌ 未找到构建产物"
    exit 1
fi

echo "==> 固定身份签名（iMac Local Signing）…"
codesign --force --sign "$LOCAL_IDENTITY" "$APP"
codesign --verify "$APP"
# 注意：Authority 行只在 verbose≥2 时输出（-dv 拿不到，会误报）
AUTH=$(codesign -dvv "$APP" 2>&1 | grep -m1 "^Authority=" || true)
if [ "$AUTH" != "Authority=iMac Local Signing" ]; then
    echo "❌ 签名身份异常，实际为：${AUTH:-<空>}（应固定为 iMac Local Signing）"
    exit 1
fi

echo "==> 完成: $APP"
if pgrep -x iMac >/dev/null; then
    pkill -x iMac
    sleep 1
fi
open "$APP"
echo "✅ 已启动（签名身份固定，授权不会随构建丢失）"

#!/bin/bash
# iMac 构建 + 稳定签名脚本
# 为什么需要：Debug 默认临时签名（adhoc），每次构建指纹变化，系统 TCC 会把
# 新构建当成陌生 app 导致辅助功能/屏幕录制授权失效。用固定的开发证书重签后，
# 授权一次永久有效。
# 注意：首次运行 codesign 可能弹钥匙串访问授权，点「始终允许」。

set -e
cd "$(dirname "$0")"

IDENTITY="Apple Development: godlith@126.com (5J25TCL9RY)"

echo "==> 构建…"
xcodebuild -project iMac.xcodeproj -scheme iMac -configuration Debug build -quiet

APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/iMac-*/Build/Products/Debug/iMac.app | head -1)
if [ -z "$APP" ]; then
    echo "❌ 未找到构建产物"
    exit 1
fi

echo "==> 用开发证书重签…"
codesign --force --sign "$IDENTITY" "$APP"

echo "==> 完成: $APP"
if pgrep -x iMac >/dev/null; then
    pkill -x iMac
    sleep 1
fi
open "$APP"
echo "✅ 已启动（签名身份固定，授权不会再丢失）"

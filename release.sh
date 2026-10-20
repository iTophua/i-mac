#!/bin/bash
# iMac 打包安装脚本：Release 构建 + 固定身份签名 + 安装到 /Applications
#
# 用法：
#   ./release.sh        构建正式版并安装到 /Applications，随后启动
#   ./release.sh dmg    安装之外，另产出分发用 DMG（dist/iMac.dmg）
#
# 授权说明：与 build.sh 同用 "iMac Local Signing" 本地证书——TCC
# （屏幕录制/辅助功能）按签名身份识别 app，装进 /Applications 的正式版
# 与开发版共享授权，移动位置不丢。
set -e
cd "$(dirname "$0")"

IDENTITY="iMac Local Signing"
CONFIGURATION=Release
INSTALL_DIR="/Applications"
APP_NAME="iMac.app"

echo "==> Release 构建…"
# SWIFT_COMPILATION_MODE=incremental：Release 默认的 wholemodule（WMO）在
# Xcode 27 beta 的 xcodebuild CLI 下有缓存失效 bug——零改动也会把全部
# SwiftPM 依赖包 + 主模块从头重编（实测每次 ~5 分钟；命令行覆盖会应用到
# 包括依赖包在内的所有 target）。改 incremental 后零改动构建 ~8s，且按文件
# 粒度增量 + 并行（WMO 几乎串行）。代价是失去跨文件优化，对常驻工具类 app
# 的运行性能影响可忽略。Xcode 修复 WMO 缓存后可去掉此行。
xcodebuild -project iMac.xcodeproj -scheme iMac -configuration "$CONFIGURATION" build -quiet SWIFT_COMPILATION_MODE=incremental

APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/iMac-*/Build/Products/$CONFIGURATION/$APP_NAME 2>/dev/null | head -1)
if [ -z "$APP" ]; then
    echo "❌ 未找到 Release 构建产物"
    exit 1
fi

echo "==> 嵌入 SPM 动态框架（PackageFrameworks → Contents/Frameworks）…"
# SwiftPM 的动态框架产物落在 Products/<C>/PackageFrameworks/，不会自动进
# app 包（Debug 靠 Xcode 注入的 DerivedData 绝对 rpath 运行；拷出即崩：
# Library not loaded @rpath/Ifrit.framework）。这里统一嵌入并逐一签名。
PF_DIR=$(dirname "$APP")/PackageFrameworks
FW_DIR="$APP/Contents/Frameworks"
mkdir -p "$FW_DIR"
if [ -d "$PF_DIR" ]; then
    for fw in "$PF_DIR"/*.framework; do
        [ -d "$fw" ] || continue
        name=$(basename "$fw")
        if [ ! -d "$FW_DIR/$name" ]; then
            ditto "$fw" "$FW_DIR/$name"
            codesign --force --sign "$IDENTITY" "$FW_DIR/$name"
            echo "    已嵌入 $name"
        fi
    done
fi

echo "==> 固定身份签名（$IDENTITY）…"
codesign --force --sign "$IDENTITY" "$APP"
codesign --verify "$APP"
AUTH=$(codesign -dvv "$APP" 2>&1 | grep -m1 "^Authority=" || true)
if [ "$AUTH" != "Authority=$IDENTITY" ]; then
    echo "❌ 签名身份异常，实际为：${AUTH:-<空>}（应固定为 $IDENTITY）"
    exit 1
fi

echo "==> 停止正在运行的 iMac…"
if pgrep -x iMac >/dev/null; then
    pkill -x iMac
    sleep 1
fi

echo "==> 安装到 $INSTALL_DIR…"
rm -rf "$INSTALL_DIR/$APP_NAME"
ditto "$APP" "$INSTALL_DIR/$APP_NAME"
codesign --verify "$INSTALL_DIR/$APP_NAME"

VERSION=$(defaults read "$INSTALL_DIR/$APP_NAME/Contents/Info" CFBundleShortVersionString)
echo "==> 已安装：$INSTALL_DIR/$APP_NAME（v$VERSION）"

if [ "$1" == "dmg" ]; then
    echo "==> 打包 DMG…"
    mkdir -p dist/staging
    rm -rf dist/staging/*
    ditto "$INSTALL_DIR/$APP_NAME" "dist/staging/$APP_NAME"
    ln -sfn /Applications dist/staging/Applications
    rm -f dist/iMac.dmg
    hdiutil create -volname "iMac" \
        -srcfolder dist/staging \
        -ov -format UDZO \
        dist/iMac.dmg -quiet
    rm -rf dist/staging
    echo "==> DMG：dist/iMac.dmg（拖入 Applications 即可安装到其他 Mac；其他机器首次使用需重新授权辅助功能/屏幕录制）"
fi

open "$INSTALL_DIR/$APP_NAME"
echo "✅ 已从 /Applications 启动正式版（开发调试仍用 ./build.sh，互不冲突）"

#!/bin/bash
# iMac 本机安装脚本：构建并签名正式版（scripts/build-release.sh）+ 安装到 /Applications + 启动
#
# 用法：
#   ./release.sh        构建正式版并安装到 /Applications，随后启动
#   ./release.sh dmg    安装之外，另产出分发用 DMG（dist/iMac.dmg）
#
# 对外发布走 GitHub Actions：推送 vX.Y.Z 的 tag 后自动构建并建 Release
# （.github/workflows/release.yml），装好的 app 在「关于与更新」里在线升级。
#
# 授权说明：与 build.sh 同用 "iMac Local Signing" 本地证书——TCC
# （屏幕录制/辅助功能）按签名身份识别 app，装进 /Applications 的正式版
# 与开发版共享授权，移动位置不丢。
set -e
cd "$(dirname "$0")"

INSTALL_DIR="/Applications"
APP_NAME="iMac.app"

PRODUCT_FILE=$(mktemp -t imac-release-product)
trap 'rm -f "$PRODUCT_FILE"' EXIT
scripts/build-release.sh "$PRODUCT_FILE"
APP=$(sed -n 's/^PRODUCT=//p' "$PRODUCT_FILE" | tail -1)
if [ -z "${APP}" ]; then
    echo "❌ 构建脚本没有给出产物路径"
    exit 1
fi

printf '==> 停止正在运行的 iMac…\n'
if pgrep -x iMac >/dev/null; then
    pkill -x iMac
    sleep 1
fi

printf '==> 安装到 %s…\n' "${INSTALL_DIR}"
rm -rf "$INSTALL_DIR/$APP_NAME"
ditto "$APP" "$INSTALL_DIR/$APP_NAME"
codesign --verify --deep --strict "$INSTALL_DIR/$APP_NAME"

VERSION=$(defaults read "$INSTALL_DIR/$APP_NAME/Contents/Info" CFBundleShortVersionString)
BUILD=$(defaults read "$INSTALL_DIR/$APP_NAME/Contents/Info" CFBundleVersion)
printf '==> 已安装：%s/%s（v%s，构建 %s）\n' "${INSTALL_DIR}" "${APP_NAME}" "${VERSION}" "${BUILD}"

if [ "$1" == "dmg" ]; then
    printf '==> 打包 DMG…\n'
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
    printf '==> DMG：dist/iMac.dmg（拖入 Applications 即可安装到其他 Mac；其他机器首次使用需重新授权辅助功能/屏幕录制）\n'
fi

open "$INSTALL_DIR/$APP_NAME"
echo "✅ 已从 /Applications 启动正式版（开发调试仍用 ./build.sh，互不冲突）"

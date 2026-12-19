#!/bin/bash
# CI 专用：把签名证书（仓库 Secrets 里的 p12）导进一个临时钥匙串，供 xcodebuild / codesign 使用。
# 本机不需要——证书本来就在登录钥匙串里。
#
# 环境变量：P12_BASE64      证书 p12 的 base64（Secrets: MACOS_SIGNING_P12）
#          P12_PASSWORD    p12 的密码（Secrets: MACOS_SIGNING_PASSWORD）
set -eu

if [ -z "${P12_BASE64:-}" ] || [ -z "${P12_PASSWORD:-}" ]; then
    echo "❌ 缺少 Secrets：MACOS_SIGNING_P12 / MACOS_SIGNING_PASSWORD"
    exit 1
fi

WORK="${RUNNER_TEMP:-$(mktemp -d)}"
KEYCHAIN="${WORK}/signing.keychain-db"
KEYCHAIN_PASSWORD=$(uuidgen)
P12="${WORK}/signing.p12"

cleanup() {
    rm -f "${P12}"
    security delete-keychain "${KEYCHAIN}" 2>/dev/null || true
}
trap cleanup EXIT

printf '%s' "${P12_BASE64}" | base64 --decode > "${P12}"

security create-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security set-keychain-settings -lut 21600 "${KEYCHAIN}"
security unlock-keychain -p "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}"
security import "${P12}" -k "${KEYCHAIN}" -P "${P12_PASSWORD}" -T /usr/bin/codesign -T /usr/bin/security
# 不设分区表的话 codesign 拿到私钥也签不动（钥匙串不放行）
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "${KEYCHAIN_PASSWORD}" "${KEYCHAIN}" >/dev/null
# 放进搜索列表：codesign 按 "iMac Local Signing" 这个名字找身份
security list-keychain -d user -s "${KEYCHAIN}" login.keychain-db

echo "==> 可用的签名身份："
security find-identity -v -p codesigning | sed -E 's/[0-9A-F]{40}/<hash>/'

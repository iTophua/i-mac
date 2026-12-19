#!/bin/bash
# 把构建好的 iMac.app 打成 Sparkle 更新包：zip → EdDSA 签名 → appcast.xml + 版本说明。
# 推送 tag 后由 CI 调用；本机要手工补发时也能用——HEAD 必须正好在 vX.Y.Z 的 tag 上。
#
# 用法：scripts/package-update.sh <iMac.app> <输出目录>
#   环境变量：SPARKLE_BIN          sign_update 所在目录（scripts/build-release.sh 会给出）
#            SPARKLE_PRIVATE_KEY  base64 的 EdDSA 私钥；没设就读 .certs/sparkle_eddsa.seed
#   产物：<输出目录>/iMac-<版本>.zip、appcast.xml、release-notes-<版本>.html
set -eu
cd "$(dirname "$0")/.."

APP="${1:?用法: package-update.sh <iMac.app> <输出目录>}"
OUT="${2:?用法: package-update.sh <iMac.app> <输出目录>}"
IDENTITY="iMac Local Signing"
SPARKLE_BIN="${SPARKLE_BIN:-}"
# 没给 SPARKLE_BIN 就从产物路径推：产物在 <dd>/Build/Products/<配置>/，SourcePackages 在 <dd>/ 下
if [ -z "${SPARKLE_BIN}" ] && [ -d "${APP}" ]; then
    CANDIDATE=$(cd "$(dirname "${APP}")/../../.." 2>/dev/null && pwd)/SourcePackages/artifacts/sparkle/Sparkle/bin
    if [ -x "${CANDIDATE}/sign_update" ]; then
        SPARKLE_BIN="${CANDIDATE}"
    fi
fi

TAG=$(git describe --tags --exact-match --match 'v[0-9]*' HEAD 2>/dev/null || true)
if [ -z "${TAG}" ]; then
    echo "❌ HEAD 不在 vX.Y.Z 的 tag 上，不出发布包（当前：$(git log --format=%h -1)）"
    exit 1
fi
VERSION="${TAG#v}"
if [ ! -x "${SPARKLE_BIN}/sign_update" ]; then
    echo "❌ 找不到 sign_update（SPARKLE_BIN=${SPARKLE_BIN:-未设}）"
    exit 1
fi

echo "==> 核对产物签名…"
codesign --verify --deep --strict "${APP}"
AUTH=$(codesign -dvv "${APP}" 2>&1 | grep -m1 "^Authority=" || true)
if [ "${AUTH}" != "Authority=${IDENTITY}" ]; then
    echo "❌ 签名身份不对：${AUTH:-<空>}（应固定为 ${IDENTITY}）"
    exit 1
fi

mkdir -p "${OUT}"
ZIP="${OUT}/iMac-${VERSION}.zip"
echo "==> 打包 ${ZIP}…"
rm -f "${ZIP}"
ditto -c -k --sequesterRsrc --keepParent "${APP}" "${ZIP}"

echo "==> EdDSA 签名…"
if [ -n "${SPARKLE_PRIVATE_KEY:-}" ]; then
    KEY="${SPARKLE_PRIVATE_KEY}"
else
    if [ ! -f .certs/sparkle_eddsa.seed ]; then
        echo "❌ 没有 EdDSA 私钥（SPARKLE_PRIVATE_KEY 或 .certs/sparkle_eddsa.seed）"
        exit 1
    fi
    KEY=$(cat .certs/sparkle_eddsa.seed)
fi
SIG_LINE=$(printf '%s\n' "${KEY}" | "${SPARKLE_BIN}/sign_update" --ed-key-file - "${ZIP}")
echo "    ${SIG_LINE}"

# 自己验一遍：签名和包对不上、或者钥匙不对，就别往下走
SIG=$(printf '%s\n' "${SIG_LINE}" | sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p')
if [ -z "${SIG}" ] || ! printf '%s\n' "${KEY}" | "${SPARKLE_BIN}/sign_update" --verify --ed-key-file - "${ZIP}" "${SIG}" >/dev/null 2>&1; then
    echo "❌ 刚签的包验不过"
    exit 1
fi

echo "==> 生成 appcast.xml 和版本说明…"
REPO=$(git remote get-url origin 2>/dev/null | sed -nE 's#^(git@github.com:|https://github.com/)##; s#\.git$##p' | head -1)
python3 scripts/make_appcast.py \
    --tag "${TAG}" \
    --archive "${ZIP}" \
    --signature-line "${SIG_LINE}" \
    --info-plist "${APP}/Contents/Info.plist" \
    --out-dir "${OUT}" \
    --repo "${REPO:-iTophua/i-mac}"

echo "✅ 更新包就绪：${ZIP}"

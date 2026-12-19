#!/bin/bash
# 把 CI 发版要用的三样东西放进 GitHub 仓库 Secrets（只做一次；换了钥匙再跑）：
#   MACOS_SIGNING_P12       签名证书的 p12（base64）——用 .certs/ 里的证书和私钥现打一个包
#   MACOS_SIGNING_PASSWORD  上面这个 p12 的密码（随机生成，只进 Secrets，别处不落盘）
#   SPARKLE_PRIVATE_KEY     EdDSA 私钥（.certs/sparkle_eddsa.seed）
# 用法：scripts/set-ci-secrets.sh     需要 gh 已登录、对这个仓库有 admin 权限
set -eu
cd "$(dirname "$0")/.."

REPO=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
for f in .certs/imac_local.key .certs/imac_local.crt .certs/sparkle_eddsa.seed; do
    if [ ! -f "$f" ]; then
        echo "❌ 缺 ${f}"
        exit 1
    fi
done

WORK=$(mktemp -d)
trap 'rm -rf "${WORK}"' EXIT
PASSWORD=$(uuidgen)
# -legacy：旧式加密的 p12，macOS 的钥匙串最认这种
openssl pkcs12 -export -legacy -out "${WORK}/signing.p12" \
    -inkey .certs/imac_local.key -in .certs/imac_local.crt -passout "pass:${PASSWORD}"

echo "==> 写入 ${REPO} 的 Secrets…"
base64 -i "${WORK}/signing.p12" | gh secret set MACOS_SIGNING_P12 --repo "$REPO"
gh secret set MACOS_SIGNING_PASSWORD --repo "$REPO" --body "${PASSWORD}"
gh secret set SPARKLE_PRIVATE_KEY --repo "$REPO" --body "$(cat .certs/sparkle_eddsa.seed)"
gh secret list --repo "$REPO"
echo "✅ 完成。私钥只在本机的 .certs/ 和 Secrets 里，别处不留副本"

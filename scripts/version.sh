#!/bin/bash
# 统一的版本号来源：git tag vX.Y.Z（没有 tag 时回落到 project.yml 的基准版本）+ 提交数当构建号。
#
# 用法：
#   VERSION=$(scripts/version.sh version)   # 0.1.0
#   BUILD=$(scripts/version.sh build)       # 515
#   scripts/version.sh                      # 一次打印 VERSION=… BUILD=…
#
# 为什么要统一：Sparkle 靠 CFBundleVersion 比较新旧。CI 发的包和本机 release.sh 装的包
# 必须用同一套算法，否则本机装的开发包会被当成旧版本，提示「升级」回发布版。
# Xcode 里直接 ⌘R 不经过这里，用的是 project.yml 里的基准值 0.1.0 / 1（开发构建不参与更新）。
set -eu
cd "$(dirname "$0")/.."

base_version() {
    sed -n 's/^    MARKETING_VERSION: "\(.*\)"$/\1/p' project.yml | head -1
}

version() {
    local tag=""
    tag=$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null) || true
    if [ -n "${tag}" ]; then
        printf '%s' "${tag#v}"
    else
        base_version
    fi
}

build() {
    git rev-list --count HEAD 2>/dev/null || printf '1'
}

case "${1:-all}" in
    version) version ;;
    build) build ;;
    all) printf 'VERSION=%s\nBUILD=%s\n' "$(version)" "$(build)" ;;
    *) echo "用法: $0 [version|build|all]" >&2; exit 2 ;;
esac

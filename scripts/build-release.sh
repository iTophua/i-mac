#!/bin/bash
# Release 构建 + 嵌入 SPM 动态框架 + 固定身份签名。只产出，不安装、不启动：
#   release.sh                          拿它的产物装到 /Applications
#   .github/workflows/release.yml       推送 tag 时拿它出包发 Release
#
# 用法：scripts/build-release.sh [产物路径输出文件]
#   最后一行打印 PRODUCT=<产物路径>；给了输出文件就同时把这一行写进去
#   版本号 / 构建号来自 scripts/version.sh（tag + 提交数）
#   环境变量 DERIVED_DATA=<路径>：指定构建目录（CI 用）；不设就和 Xcode 共享 DerivedData
#            DRY_RUN=1：ad-hoc 签名、不核对身份（CI 手动演练用，产物不能发布）
#   本机跑默认限流（别把整机 CPU / 内存顶满；CI 上自动放开）：
#            BUILD_JOBS=<n>          并发编译任务数上限，本机默认 2（0 = 不加 -jobs）
#            ONLY_ACTIVE_ARCH=0      本机默认只编当前架构；设 0 恢复双架构
#            LOW_PRIORITY=0          本机关掉 nice -n 19 和跳过 dSYM / 索引库
set -e
cd "$(dirname "$0")/.."

IDENTITY="iMac Local Signing"
CONFIGURATION=Release
APP_NAME="iMac.app"
PRODUCT_OUT="${1:-}"

VERSION=$(scripts/version.sh version)
BUILD=$(scripts/version.sh build)

printf '==> Release 构建 %s (%s)…\n' "${VERSION}" "${BUILD}"
# SWIFT_COMPILATION_MODE=incremental：Release 默认的 wholemodule（WMO）在
# Xcode 27 beta 的 xcodebuild CLI 下有缓存失效 bug——零改动也会把全部
# SwiftPM 依赖包 + 主模块从头重编（实测每次 ~5 分钟；命令行覆盖会应用到
# 包括依赖包在内的所有 target）。改 incremental 后零改动构建 ~8s，且按文件
# 粒度增量 + 并行（WMO 几乎串行）。代价是失去跨文件优化，对常驻工具类 app
# 的运行性能影响可忽略。Xcode 修复 WMO 缓存后可去掉此行。
XCODEBUILD_ARGS=(
    -project iMac.xcodeproj
    -scheme iMac
    -configuration "$CONFIGURATION"
    build
    -quiet
    SWIFT_COMPILATION_MODE=incremental
    "MARKETING_VERSION=${VERSION}"
    "CURRENT_PROJECT_VERSION=${BUILD}"
)
if [ -n "${DERIVED_DATA:-}" ]; then
    XCODEBUILD_ARGS+=(-derivedDataPath "$DERIVED_DATA")
fi
if [ -n "${DRY_RUN:-}" ]; then
    XCODEBUILD_ARGS+=("CODE_SIGN_IDENTITY=-")
fi

# 本机限流：默认压到 2 个并发编译任务 + nice -n 19 + 只编当前架构，并跳过 dSYM 和索引库。
# xcodebuild 默认并发数 = CPU 核数，Release 默认双架构（arm64 + x86_64）且要生成 dSYM，
# 全量编译时会把 CPU / 内存顶满、整机卡顿。CI 免费构建器上不需要这层限制（自动放开）。
LOCAL_RUN=1
if [ -n "${CI:-}" ] || [ -n "${GITHUB_ACTIONS:-}" ]; then
    LOCAL_RUN=0
fi
JOBS="${BUILD_JOBS:-}"
if [ -z "$JOBS" ] && [ "$LOCAL_RUN" = 1 ]; then
    JOBS=2
fi
if [ -n "$JOBS" ] && [ "$JOBS" != "0" ]; then
    XCODEBUILD_ARGS+=(-jobs "$JOBS")
fi
if [ "$LOCAL_RUN" = 1 ] && [ "${ONLY_ACTIVE_ARCH:-1}" != "0" ]; then
    XCODEBUILD_ARGS+=(ONLY_ACTIVE_ARCH=YES)
fi
XCODEBUILD_CMD=(xcodebuild)
if [ "$LOCAL_RUN" = 1 ] && [ "${LOW_PRIORITY:-1}" != "0" ]; then
    XCODEBUILD_ARGS+=(DEBUG_INFORMATION_FORMAT=dwarf COMPILER_INDEX_STORE_ENABLE=NO)
    XCODEBUILD_CMD=(nice -n 19 xcodebuild)
fi
"${XCODEBUILD_CMD[@]}" "${XCODEBUILD_ARGS[@]}"

if [ -n "${DERIVED_DATA:-}" ]; then
    APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/$APP_NAME"
else
    APP=$(ls -d ~/Library/Developer/Xcode/DerivedData/iMac-*/Build/Products/$CONFIGURATION/$APP_NAME 2>/dev/null | head -1)
fi
if [ -z "${APP}" ] || [ ! -d "${APP}" ]; then
    echo "❌ 未找到 Release 构建产物"
    exit 1
fi

printf '==> 嵌入 SPM 动态框架（PackageFrameworks → Contents/Frameworks）…\n'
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

if [ -n "${DRY_RUN:-}" ]; then
    printf '==> 演练模式：ad-hoc 签名…\n'
    codesign --force --sign - "$APP"
else
    printf '==> 固定身份签名（%s）…\n' "${IDENTITY}"
    codesign --force --sign "$IDENTITY" "$APP"
    AUTH=$(codesign -dvv "$APP" 2>&1 | grep -m1 "^Authority=" || true)
    if [ "$AUTH" != "Authority=$IDENTITY" ]; then
        echo "❌ 签名身份异常，实际为：${AUTH:-<空>}（应固定为 ${IDENTITY}）"
        exit 1
    fi
fi
codesign --verify --deep --strict "$APP"

# sign_update 在 Sparkle 包的二进制产物里（打更新包要用）；找不到不影响构建。
# 产物在 <dd>/Build/Products/<配置>/ 下，SourcePackages 在 <dd>/ 下，往上三层
SPARKLE_BIN=$(cd "$(dirname "$APP")/../../.." && pwd)/SourcePackages/artifacts/sparkle/Sparkle/bin
if [ ! -x "$SPARKLE_BIN/sign_update" ]; then
    SPARKLE_BIN=""
fi

ACTUAL_VERSION=$(defaults read "$APP/Contents/Info" CFBundleShortVersionString)
ACTUAL_BUILD=$(defaults read "$APP/Contents/Info" CFBundleVersion)
if [ "$ACTUAL_VERSION" != "$VERSION" ] || [ "$ACTUAL_BUILD" != "$BUILD" ]; then
    echo "❌ 产物的版本号不对：${ACTUAL_VERSION} (${ACTUAL_BUILD})，应为 ${VERSION} (${BUILD})"
    exit 1
fi

echo "PRODUCT=$APP"
if [ -n "${PRODUCT_OUT}" ]; then
    {
        echo "PRODUCT=$APP"
        echo "SPARKLE_BIN=$SPARKLE_BIN"
    } > "$PRODUCT_OUT"
fi

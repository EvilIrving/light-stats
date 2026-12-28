#!/bin/bash
# 跑单元测试（与 CI 的 quality gate 同款），跑完清掉本次构建留下的重复 Finder 扩展注册。
#
# Debug 测试宿主使用独立的开发通道标识（cain.com.light-stats.dev），不与 /Applications/Light Stats.app
# 生产包共享 Bundle ID；当本机未安装 Mac Development 证书时自动以无签名构建执行单元测试。
set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT="Light Stats.xcodeproj"
SCHEME="Light Stats"
PROD_EXTENSION_ID="cain.com.light-stats.FinderMenuExtension"
DEV_EXTENSION_ID="cain.com.light-stats.dev.FinderMenuExtension"

usage() {
    cat <<'EOF'
用法: ./script/test.sh [xcodebuild test 的额外参数]

例如:
  ./script/test.sh
  ./script/test.sh -only-testing:LightStatsTests/HealthScoreServiceTests
EOF
}

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
fi

SIGN_ARGS=()
if ! security find-identity -v -p codesigning 2>/dev/null | grep -Eq 'Apple Development|Mac Developer'; then
    SIGN_ARGS=(
        "CODE_SIGNING_ALLOWED=NO"
        "CODE_SIGNING_REQUIRED=NO"
        "CODE_SIGN_IDENTITY="
        "DEVELOPMENT_TEAM="
    )
fi

xcodebuild test \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -destination 'platform=macOS' \
    ${SIGN_ARGS[@]+"${SIGN_ARGS[@]}"} \
    "$@"

# 只保留 /Applications 与 ~/Applications 下的正式/开发安装副本，DerivedData 临时副本一律注销。
stale="$(
    pluginkit -m -A -D -v -p com.apple.FinderSync 2>/dev/null \
        | grep -E "${PROD_EXTENSION_ID}|${DEV_EXTENSION_ID}" \
        | awk -F'\t' '{print $NF}' \
        | grep -Ev "^(/Applications/|${HOME}/Applications/)" \
        || true
)"

if [ -z "$stale" ]; then
    echo "✅ 插件注册干净：无 DerivedData 临时副本残留"
    exit 0
fi

while IFS= read -r path; do
    [ -n "$path" ] || continue
    echo "🧹 注销临时扩展注册: $path"
    pluginkit -r "$path" || true
done <<< "$stale"

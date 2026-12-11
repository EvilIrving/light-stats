#!/bin/bash
# 本地质量门禁（与 .github/workflows/quality.yml 对齐）：
# 依次跑 SwiftLint 严格检查、四国语言 key 覆盖校验，以及带重复插件清理的单元测试。
set -euo pipefail
cd "$(dirname "$0")/.."

usage() {
    cat <<'EOF'
用法: ./script/check.sh [--lint-only] [额外传给 ./script/test.sh 的参数]

选项:
  --lint-only   只跑 SwiftLint 严格检查与多语言 key 校验，跳过 XCTest
  -h, --help    显示本帮助
EOF
}

LINT_ONLY=0
if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
    usage
    exit 0
elif [ "${1:-}" = "--lint-only" ]; then
    LINT_ONLY=1
    shift
fi

echo "🔍 Running SwiftLint (--strict)..."
swiftlint lint --strict

./script/validate_localization.sh

if [ "$LINT_ONLY" -eq 1 ]; then
    exit 0
fi

./script/test.sh "$@"

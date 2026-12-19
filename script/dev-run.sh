#!/bin/bash
# 构建并运行与生产版完全隔离的开发版「Light Stats Dev.app」。
#
# 解决两个核心痛点：
# 1. 与 /Applications/Light Stats.app 生产版零冲突：
#    - 独立 Bundle ID：cain.com.light-stats.dev（扩展：cain.com.light-stats.dev.FinderMenuExtension）
#    - 独立显示名与安装路径：/Applications/Light Stats Dev.app（系统权限列表显示 Light Stats Dev）
#    - 独立 App Group、CFMessagePort 端口、UserDefaults 与 Application Support/Light Stats Dev 目录
#    - 不会杀死、覆盖或破坏正在运行的生产版及其辅助功能/屏幕录制权限，两个版本可同时并排运行。
# 2. 开发版自身跨无限次重编不丢权限：
#    - 在 ~/.config/light-stats-dev/ 下自动生成并永久复用专用代码签名钥匙串与 10 年期证书
#      「Light Stats Dev Signing」。签名生成的 Designated Requirement 固定绑定
#      `identifier "cain.com.light-stats.dev" and certificate leaf = H"<固定指纹>"`（不含二进制 cdhash），
#      即使本机未安装 Apple 开发者证书，首次在系统设置授权一次后，后续任意改代码重编均自动继承权限。

set -euo pipefail
cd "$(dirname "$0")/.."

PROJECT="Light Stats.xcodeproj"
SCHEME="Light Stats"
SOURCE_APP_NAME="Light Stats"
DEV_APP_NAME="Light Stats Dev"
DEV_BUNDLE_ID="cain.com.light-stats.dev"
DEV_EXTENSION_ID="cain.com.light-stats.dev.FinderMenuExtension"
DEV_ENTITLEMENTS="Light Stats/LightStats.dev.entitlements"
DEV_EXT_ENTITLEMENTS="FinderMenuExtension/FinderMenuExtension.dev.entitlements"

CONFIGURATION="Debug"
LAUNCH_AFTER_INSTALL=1
SYNC_PROD_PREFS=0

usage() {
    cat <<'EOF'
用法: ./script/dev-run.sh [选项]

选项:
  --release           使用 Release 编译优化（仍保持 Light Stats Dev 独立身份与权限）
  --no-launch         仅构建并安装 Light Stats Dev.app，不自动启动
  --sync-prod-prefs   单向将生产版当前偏好设置复制一份到开发版（不影响生产版）
  -h, --help          显示帮助
EOF
}

while [ $# -gt 0 ]; do
    case "$1" in
        --release)
            CONFIGURATION="Release"
            shift
            ;;
        --no-launch)
            LAUNCH_AFTER_INSTALL=0
            shift
            ;;
        --sync-prod-prefs)
            SYNC_PROD_PREFS=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "❌ 未知参数: $1"
            usage
            exit 1
            ;;
    esac
done

if [ -w "/Applications" ]; then
    INSTALL_DIR="/Applications"
else
    INSTALL_DIR="$HOME/Applications"
    mkdir -p "$INSTALL_DIR"
fi
INSTALL_PATH="$INSTALL_DIR/$DEV_APP_NAME.app"

if git describe --tags --long >/dev/null 2>&1; then
    DESCRIBE="$(git describe --tags --long --dirty 2>/dev/null)"
    BASE="$(printf '%s' "$DESCRIBE" | sed 's/^v//; s/-[0-9][0-9]*-g[0-9a-f]*.*$//')"
    AHEAD="$(printf '%s' "$DESCRIBE" | sed -n 's/.*-\([0-9][0-9]*\)-g[0-9a-f].*/\1/p')"
    VERSION="${BASE}-dev.${AHEAD:-0}"
    case "$DESCRIBE" in *-dirty) VERSION="${VERSION}.dirty" ;; esac
else
    VERSION="1.0.0-dev"
fi

SIGN_STATE_DIR="$HOME/.config/light-stats-dev"
DEV_KEYCHAIN="$SIGN_STATE_DIR/signing.keychain-db"
DEV_PASS_FILE="$SIGN_STATE_DIR/keychain.pass"
DEV_CERT_CN="Light Stats Dev Signing"

ensure_persistent_dev_certificate() {
    mkdir -p "$SIGN_STATE_DIR"
    chmod 700 "$SIGN_STATE_DIR"

    if [ -f "$DEV_KEYCHAIN" ] && [ -f "$DEV_PASS_FILE" ]; then
        local kc_pass
        kc_pass="$(cat "$DEV_PASS_FILE")"
        security unlock-keychain -p "$kc_pass" "$DEV_KEYCHAIN" 2>/dev/null || true
        if security find-identity -p codesigning "$DEV_KEYCHAIN" 2>/dev/null | grep -q "$DEV_CERT_CN"; then
            return 0
        fi
    fi

    echo "🔐 首次初始化本机持久开发签名证书 ($DEV_CERT_CN)..."
    rm -f "$DEV_KEYCHAIN" "$DEV_PASS_FILE"
    local kc_pass
    kc_pass="$(openssl rand -hex 24)"
    printf '%s' "$kc_pass" > "$DEV_PASS_FILE"
    chmod 600 "$DEV_PASS_FILE"

    local tmp_dir
    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "$tmp_dir"' RETURN

    cat > "$tmp_dir/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $DEV_CERT_CN
O = Light Stats Local Development
[ext]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$tmp_dir/dev.key" \
        -out "$tmp_dir/dev.crt" \
        -days 3650 \
        -config "$tmp_dir/openssl.cnf" >/dev/null 2>&1

    if ! openssl pkcs12 -export -legacy \
        -inkey "$tmp_dir/dev.key" \
        -in "$tmp_dir/dev.crt" \
        -out "$tmp_dir/dev.p12" \
        -passout "pass:$kc_pass" >/dev/null 2>&1; then
        openssl pkcs12 -export \
            -inkey "$tmp_dir/dev.key" \
            -in "$tmp_dir/dev.crt" \
            -out "$tmp_dir/dev.p12" \
            -passout "pass:$kc_pass" >/dev/null 2>&1
    fi

    security create-keychain -p "$kc_pass" "$DEV_KEYCHAIN"
    security set-keychain-settings "$DEV_KEYCHAIN"
    security unlock-keychain -p "$kc_pass" "$DEV_KEYCHAIN"
    security import "$tmp_dir/dev.p12" -k "$DEV_KEYCHAIN" -P "$kc_pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$kc_pass" "$DEV_KEYCHAIN" >/dev/null
    rm -rf "$tmp_dir"
    trap - RETURN
}

ensure_persistent_dev_certificate
KC_PASS="$(cat "$DEV_PASS_FILE")"
security unlock-keychain -p "$KC_PASS" "$DEV_KEYCHAIN"

BUILD_ROOT="build/dev"
DERIVED_DIR="$BUILD_ROOT/DerivedData"
STAGE_DIR="$BUILD_ROOT/stage"
STAGED_APP="$STAGE_DIR/$DEV_APP_NAME.app"
BUILD_LOG="$BUILD_ROOT/xcodebuild.log"

echo "🔨 构建 $DEV_APP_NAME ($CONFIGURATION · $VERSION)..."
mkdir -p "$BUILD_ROOT"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR"

set +e
xcodebuild build \
    -project "$PROJECT" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$DERIVED_DIR" \
    ARCHS=arm64 \
    MARKETING_VERSION="$VERSION" \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO > "$BUILD_LOG" 2>&1
BUILD_STATUS=$?
set -e

if [ "$BUILD_STATUS" -ne 0 ]; then
    echo "❌ 构建失败 (exit $BUILD_STATUS):"
    grep -E "error:|: error |FAILED" "$BUILD_LOG" || tail -80 "$BUILD_LOG"
    exit "$BUILD_STATUS"
fi

BUILT_APP="$DERIVED_DIR/Build/Products/$CONFIGURATION/$SOURCE_APP_NAME.app"
cp -R "$BUILT_APP" "$STAGED_APP"

# 立即移除 DerivedData 下未签名的 .app / .appex，避免 pkd 误扫临时产物。
rm -rf "$BUILT_APP" "$DERIVED_DIR/Build/Products/$CONFIGURATION/FinderMenuExtension.appex"

EXT_PATH="$STAGED_APP/Contents/PlugIns/FinderMenuExtension.appex"
if [ -d "$EXT_PATH" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DEV_EXTENSION_ID" "$EXT_PATH/Contents/Info.plist"
    /usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName Light Stats Dev Finder Menu" "$EXT_PATH/Contents/Info.plist"
fi
/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier $DEV_BUNDLE_ID" "$STAGED_APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $DEV_APP_NAME" "$STAGED_APP/Contents/Info.plist" 2>/dev/null \
    || /usr/libexec/PlistBuddy -c "Add :CFBundleDisplayName string $DEV_APP_NAME" "$STAGED_APP/Contents/Info.plist"

echo "✍️  使用持久开发证书签名..."
if [ -d "$EXT_PATH" ]; then
    codesign --force --options runtime \
        --keychain "$DEV_KEYCHAIN" \
        --entitlements "$DEV_EXT_ENTITLEMENTS" \
        --sign "$DEV_CERT_CN" \
        "$EXT_PATH"
fi
codesign --force --options runtime \
    --keychain "$DEV_KEYCHAIN" \
    --entitlements "$DEV_ENTITLEMENTS" \
    --sign "$DEV_CERT_CN" \
    "$STAGED_APP"

codesign --verify --strict --deep "$STAGED_APP"

# 仅退出开发版自身进程（按完整安装路径匹配），绝不触碰 /Applications/Light Stats.app 生产版进程。
if pgrep -f "$INSTALL_PATH/Contents/MacOS/" >/dev/null 2>&1; then
    echo "🛑 退出旧的 $DEV_APP_NAME 实例（生产版保持运行不受影响）..."
    pkill -TERM -f "$INSTALL_PATH/Contents/MacOS/" 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -f "$INSTALL_PATH/Contents/MacOS/" >/dev/null 2>&1 || break
        sleep 0.15
    done
    pkill -9 -f "$INSTALL_PATH/Contents/MacOS/" 2>/dev/null || true
fi

rm -rf "$INSTALL_PATH"
ditto "$STAGED_APP" "$INSTALL_PATH"
rm -rf "$STAGE_DIR"

# 清理非安装目录的临时扩展注册，仅保留正式安装路径。
stale="$(
    pluginkit -m -A -D -v -p com.apple.FinderSync 2>/dev/null \
        | grep -E "cain\.com\.light-stats(\.dev)?\.FinderMenuExtension" \
        | awk -F'\t' '{print $NF}' \
        | grep -Ev "^(/Applications/|${HOME}/Applications/)" \
        || true
)"
if [ -n "$stale" ]; then
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        pluginkit -r "$path" 2>/dev/null || true
    done <<< "$stale"
fi

if [ "$SYNC_PROD_PREFS" = "1" ]; then
    TMP_PLIST="$(mktemp)"
    if defaults export "cain.com.light-stats" "$TMP_PLIST" 2>/dev/null; then
        defaults import "$DEV_BUNDLE_ID" "$TMP_PLIST"
        echo "🔄 已将生产版偏好单向同步至开发版 ($DEV_BUNDLE_ID)"
    fi
    rm -f "$TMP_PLIST"
fi

DR_SUMMARY="$(codesign -dr - "$INSTALL_PATH" 2>&1 | sed -n 's/^designated => //p')"
echo "✅ 已安装: $INSTALL_PATH"
echo "   Bundle ID : $DEV_BUNDLE_ID"
echo "   签名锚点  : $DR_SUMMARY"

if [ "$LAUNCH_AFTER_INSTALL" = "1" ]; then
    echo "🚀 启动 $INSTALL_PATH..."
    open "$INSTALL_PATH"
fi

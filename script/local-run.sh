#!/bin/bash
set -euo pipefail

# 本地跑一份和线上发布同构的签名 Release：同一个 Developer ID、同一套 entitlements、
# 同一个 bundle id，只是不出 DMG、不公证，直接覆盖 /Applications/Light Stats.app 后启动。
#
# 辅助功能（系统与 App 保护覆盖）、屏幕录制、Finder 扩展直接沿用已授权的生产身份，无需重配权限。
# 当登录钥匙串中未挂载 Developer ID 证书时，若本机 ~/Library/Developer/Apple/copy-1 下存在备份 .p12，
# 自动在一次性临时钥匙串中补齐中间 CA 链完成签名，并在退出时销毁临时钥匙串与恢复原钥匙串搜索列表。
cd "$(dirname "$0")/.."

APP_NAME="Light Stats"
INSTALL_PATH="/Applications/$APP_NAME.app"

TMP_SIGN_DIR=""
TMP_KC=""
ORIG_KEYCHAINS=()

cleanup_temp_keychain() {
    if [ -n "$TMP_KC" ]; then
        if [ "${#ORIG_KEYCHAINS[@]}" -gt 0 ]; then
            security list-keychains -d user -s "${ORIG_KEYCHAINS[@]}" 2>/dev/null || true
        fi
        security delete-keychain "$TMP_KC" 2>/dev/null || true
    fi
    if [ -n "$TMP_SIGN_DIR" ] && [ -d "$TMP_SIGN_DIR" ]; then
        rm -rf "$TMP_SIGN_DIR"
    fi
}
trap cleanup_temp_keychain EXIT

if [ -z "${DEVELOPER_ID:-}" ]; then
    DEVELOPER_ID="$(security find-identity -v -p codesigning 2>/dev/null | grep -o 'Developer ID Application: [^"]*' | head -1 || true)"
fi

if [ -z "${DEVELOPER_ID:-}" ]; then
    FALLBACK_P12="$HOME/Library/Developer/Apple/copy-1/macos-developer-id-QZZ878S3NS.p12"
    FALLBACK_PASS="$HOME/Library/Developer/Apple/copy-1/macos-developer-id-QZZ878S3NS.password.txt"
    if [ -f "$FALLBACK_P12" ] && [ -f "$FALLBACK_PASS" ]; then
        while IFS= read -r line; do
            cleaned="$(printf "%s" "$line" | sed 's/^[[:space:]]*"//; s/"[[:space:]]*$//')"
            [ -n "$cleaned" ] && ORIG_KEYCHAINS+=("$cleaned")
        done < <(security list-keychains -d user)

        TMP_SIGN_DIR="$(mktemp -d)"
        TMP_KC="$TMP_SIGN_DIR/prod-sign.keychain-db"
        TMP_KC_PASS="$(openssl rand -hex 24)"

        security create-keychain -p "$TMP_KC_PASS" "$TMP_KC"
        security set-keychain-settings -lut 21600 "$TMP_KC"
        security unlock-keychain -p "$TMP_KC_PASS" "$TMP_KC"

        if [ -d "$INSTALL_PATH" ]; then
            (cd "$TMP_SIGN_DIR" && codesign -d --extract-certificates "$INSTALL_PATH" 2>/dev/null || true)
            for idx in 1 2; do
                if [ -f "$TMP_SIGN_DIR/codesign$idx" ]; then
                    mv "$TMP_SIGN_DIR/codesign$idx" "$TMP_SIGN_DIR/codesign$idx.cer"
                    security import "$TMP_SIGN_DIR/codesign$idx.cer" -k "$TMP_KC" >/dev/null 2>&1 || true
                fi
            done
        fi

        P12_SECRET="$(tr -d '\r\n' < "$FALLBACK_PASS")"
        security import "$FALLBACK_P12" -k "$TMP_KC" -P "$P12_SECRET" -A -T /usr/bin/codesign -T /usr/bin/security >/dev/null
        unset P12_SECRET
        security set-key-partition-list -S apple-tool:,apple: -s -k "$TMP_KC_PASS" "$TMP_KC" >/dev/null
        security list-keychains -d user -s "$TMP_KC" "${ORIG_KEYCHAINS[@]}"

        DEVELOPER_ID="$(security find-identity -v -p codesigning "$TMP_KC" 2>/dev/null | grep -o 'Developer ID Application: [^"]*' | head -1 || true)"
    fi
fi

if [ -z "${DEVELOPER_ID:-}" ]; then
    echo "❌ 覆盖 $INSTALL_PATH 需要 Developer ID Application 证书。"
    echo "   没有它，系统会把新包当成另一个 App，辅助功能等权限要重新开。"
    exit 1
fi
export DEVELOPER_ID

echo "🛑 退出旧实例..."
pkill -9 -x "$APP_NAME" 2>/dev/null || true

SKIP_DMG=1 SKIP_NOTARIZATION=1 INSTALL_TO_APPLICATIONS=1 ./script/build.sh

echo "🚀 打开 $INSTALL_PATH..."
open "$INSTALL_PATH"
echo "✅ 完成"

#!/usr/bin/env bash
set -euo pipefail

# 免费个人 Apple ID 每 7 天一键无线重签并安装到 iPhone（同时更新内嵌的 Apple Watch App）
# 用法：
#   1. 先在 Apple/Config.xcconfig 里填好 DEVELOPMENT_TEAM，或通过环境变量传入：
#      TEAM_ID=XXXXXXXXXX ./scripts/redeploy.sh
#   2. 确保 iPhone 与 Mac 处于同一 Wi-Fi 且已开启开发者模式（首次需插线信任一次）。

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT="$ROOT_DIR/Apple/OrcaWatch.xcodeproj"
DERIVED="$ROOT_DIR/Apple/build/DerivedData"

echo "==> 正在查找已配对的 iPhone 真机..."
DEVICE_ID="${DEVICE_ID:-$(xcrun devicectl list devices --columns identifier,platform,state 2>/dev/null | awk '/iOS/ && /available|connected/ {print $1; exit}')}"
if [[ -z "${DEVICE_ID:-}" ]]; then
  echo "未找到在线的 iPhone 设备。请先打开 Xcode 确认 iPhone 已配对且解锁，或手动指定 DEVICE_ID=<udid>。"
  exit 1
fi
echo "目标 iPhone: $DEVICE_ID"

EXTRA_ARGS=()
if [[ -n "${TEAM_ID:-}" ]]; then
  EXTRA_ARGS+=("DEVELOPMENT_TEAM=$TEAM_ID")
fi

echo "==> 编译并签名 OrcaCompanion（含内嵌 OrcaWatch）..."
xcodebuild \
  -project "$PROJECT" \
  -scheme OrcaCompanion \
  -configuration Debug \
  -destination "id=$DEVICE_ID" \
  -derivedDataPath "$DERIVED" \
  -allowProvisioningUpdates \
  "${EXTRA_ARGS[@]}" \
  build

APP_PATH="$DERIVED/Build/Products/Debug-iphoneos/OrcaCompanion.app"
echo "==> 正在安装到 iPhone（watchOS App 会随之自动同步到 Apple Watch）..."
xcrun devicectl device install app --device "$DEVICE_ID" "$APP_PATH"
echo "==> 完成！已续期 7 天。"

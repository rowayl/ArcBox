#!/usr/bin/env bash
# ArcBox 一键构建：生成图标 → 编译 → 组装 .app → ad-hoc 签名
#
# 用法：
#   bash build.sh                         默认产物 dist/ArcBox.app（仅当前架构）
#   OUTPUT_DIR=~/Desktop bash build.sh    自定义产物目录
#   ARCHS="arm64 x86_64" bash build.sh    构建通用二进制（Apple Silicon + Intel）
set -eo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$PROJECT_DIR/Sources"
ICON_SRC="$PROJECT_DIR/scripts/GenerateIcon.swift"
PLIST_TEMPLATE="$PROJECT_DIR/scripts/Info.plist.template"

APP_NAME="ArcBox"
BUNDLE_ID="com.arcbox.viewer"
VERSION="${ARCBOX_VERSION:-1.0.0}"
BUILD_NUMBER="${ARCBOX_BUILD_NUMBER:-1}"
MIN_MACOS="14.0"

# 产物目录：默认项目内 dist/（已加入 .gitignore）；可用 OUTPUT_DIR 覆盖
OUTPUT_DIR="${OUTPUT_DIR:-$PROJECT_DIR/dist}"
OUTPUT_APP="$OUTPUT_DIR/${APP_NAME}.app"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ArcBoxBuild.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

# 目标架构：默认当前机器架构；ARCHS="arm64 x86_64" 可生成通用二进制
ARCHS="${ARCHS:-$(uname -m)}"

echo "==> 1/5 准备构建环境"
mkdir -p "$OUTPUT_DIR"

echo "==> 2/5 生成应用图标 (ICNS)"
swift "$ICON_SRC" "$BUILD_DIR/icon.iconset" >/dev/null
iconutil -c icns "$BUILD_DIR/icon.iconset" -o "$BUILD_DIR/AppIcon.icns"

echo "==> 3/5 编译 Swift 源码 (${ARCHS} / macOS ${MIN_MACOS}+)"
# 递归收集 Sources 下所有 .swift（保持子目录模块划分不影响编译）
SWIFT_FILES=()
while IFS= read -r f; do SWIFT_FILES+=("$f"); done < <(find "$SRC_DIR" -name '*.swift' -type f | sort)
if [ "${#SWIFT_FILES[@]}" -eq 0 ]; then
  echo "错误：未在 $SRC_DIR 找到 Swift 源文件" >&2
  exit 1
fi

BINARIES=()
for arch in $ARCHS; do
  out="$BUILD_DIR/${APP_NAME}-${arch}"
  swiftc -O -parse-as-library \
    -target "${arch}-apple-macos${MIN_MACOS}" \
    "${SWIFT_FILES[@]}" \
    -o "$out"
  BINARIES+=("$out")
done

if [ "${#BINARIES[@]}" -gt 1 ]; then
  lipo -create "${BINARIES[@]}" -output "$BUILD_DIR/${APP_NAME}"
else
  cp "${BINARIES[0]}" "$BUILD_DIR/${APP_NAME}"
fi

echo "==> 4/5 组装应用包"
# 先编译成功再替换既有产物，避免编译失败时误删旧 App
rm -rf "$OUTPUT_APP"
mkdir -p "$OUTPUT_APP/Contents/MacOS" "$OUTPUT_APP/Contents/Resources"
install -m 0755 "$BUILD_DIR/${APP_NAME}" "$OUTPUT_APP/Contents/MacOS/${APP_NAME}"
cp "$BUILD_DIR/AppIcon.icns" "$OUTPUT_APP/Contents/Resources/AppIcon.icns"

sed -e "s/@APP_NAME@/${APP_NAME}/g" \
    -e "s/@BUNDLE_ID@/${BUNDLE_ID}/g" \
    -e "s/@VERSION@/${VERSION}/g" \
    -e "s/@BUILD_NUMBER@/${BUILD_NUMBER}/g" \
    -e "s/@MIN_MACOS@/${MIN_MACOS}/g" \
    "$PLIST_TEMPLATE" > "$OUTPUT_APP/Contents/Info.plist"

echo "==> 5/5 代码签名 (ad-hoc)"
codesign --force --deep --sign - "$OUTPUT_APP" 2>/dev/null || true
touch "$OUTPUT_APP"

echo ""
echo "=============================================="
echo " ArcBox 构建完成"
echo " App:  $OUTPUT_APP"
echo " 架构: $ARCHS"
echo "=============================================="

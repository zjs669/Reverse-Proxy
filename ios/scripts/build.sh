#!/usr/bin/env bash
#
# 一键构建：gomobile bind 出 Gateway.xcframework → xcodegen 生成工程 → xcodebuild 出 .app → 打成未签名 IPA。
#
# 必须在 macOS 上跑。iOS 的编译和签名离不开 Xcode，Windows/Linux 都无法完成
# （gomobile 的 ios 目标同样依赖 Xcode 提供的 SDK 与 clang）。
#
# 用法：
#   ./scripts/build.sh              # 真机切片（默认）
#   ./scripts/build.sh --simulator  # 额外产出模拟器切片，便于在本机模拟器里试
#
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"
REPO_ROOT="$(cd .. && pwd)"

SIMULATOR=0
for arg in "$@"; do
  case "$arg" in
    --simulator) SIMULATOR=1 ;;
    *) echo "未知参数：$arg"; exit 2 ;;
  esac
done

hr() { printf '%s\n' "────────────────────────────────────────"; }

# ── 0. 前置检查 ───────────────────────────────────────────────────────────
hr
echo "检查工具链"
command -v xcodebuild >/dev/null || { echo "缺少 xcodebuild，请先安装 Xcode"; exit 1; }
command -v go        >/dev/null || { echo "缺少 go，请先安装 Go 1.26+"; exit 1; }
command -v xcodegen  >/dev/null || { echo "缺少 xcodegen，执行：brew install xcodegen"; exit 1; }

echo "  Xcode : $(xcodebuild -version | head -1)"
echo "  Go    : $(go version)"
echo "  xcodegen: $(xcodegen --version 2>/dev/null | head -1 || echo ok)"

# ── 1. gomobile ───────────────────────────────────────────────────────────
hr
echo "准备 gomobile"
if ! command -v gomobile >/dev/null; then
  echo "  未安装，正在 go install…"
  go install golang.org/x/mobile/cmd/gomobile@latest
  go install golang.org/x/mobile/cmd/gobind@latest
  export PATH="$PATH:$(go env GOPATH)/bin"
fi
# gomobile init 会缓存 iOS SDK 的编译产物，首次约 1-2 分钟。
gomobile init

# ── 2. 编译 Gateway.xcframework ───────────────────────────────────────────
hr
echo "编译 Gateway.xcframework"
cd "$REPO_ROOT"
mkdir -p ios/Frameworks

TARGETS="ios/arm64"
if [ "$SIMULATOR" = "1" ]; then
  # 模拟器是 x86_64 + arm64 双架构；gomobile 的 iossimulator 目标会给全。
  TARGETS="$TARGETS,iossimulator/amd64,iossimulator/arm64"
fi

echo "  目标：$TARGETS"
# -ldflags：去掉符号表，产物小一半；-trimpath 去掉本机路径。
gomobile bind \
  -target "$TARGETS" \
  -ldflags "-s -w" \
  -o ios/Frameworks/Gateway.xcframework \
  ./mobile

ls -la ios/Frameworks/
echo "  ✓ Gateway.xcframework 就绪"

# ── 3. 生成 Xcode 工程 ────────────────────────────────────────────────────
hr
echo "生成 Xcode 工程"
cd "$ROOT"
xcodegen generate
echo "  ✓ ReverseProxy.xcodeproj"

# ── 4. xcodebuild ────────────────────────────────────────────────────────
hr
echo "编译 App（未签名）"
xcodebuild \
  -project ReverseProxy.xcodeproj \
  -scheme ReverseProxy \
  -sdk iphoneos \
  -configuration Release \
  -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  build

APP="build/Build/Products/Release-iphoneos/ReverseProxy.app"
[ -d "$APP" ] || { echo "构建失败：找不到 $APP"; exit 1; }
echo "  ✓ $APP"

# ── 5. 打 IPA ────────────────────────────────────────────────────────────
hr
echo "打包未签名 IPA"
rm -rf build/ipa
mkdir -p build/ipa/Payload
cp -R "$APP" build/ipa/Payload/
cd build/ipa
# 用 ditto 而不是 zip：它能正确保留符号链接与权限位，zip 会破坏 .app 结构。
ditto -c -k --sequesterRsrc --keepParent Payload ReverseProxy-unsigned.ipa
cd "$ROOT"

IPA="$ROOT/build/ipa/ReverseProxy-unsigned.ipa"
ls -lh "$IPA"
hr
echo "完成"
echo "  未签名 IPA : $IPA"
echo "  下一步     : 用 Sideloadly / AltStore / Xcode 自行签名后安装"
echo "              （iOS 不允许安装未签名应用，这一步无法在脚本里代替）"

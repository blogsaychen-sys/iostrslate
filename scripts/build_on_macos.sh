#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

mkdir -p "$PROJECT_DIR/Frameworks"
mkdir -p "$PROJECT_DIR/Sources/Bridge/include/sherpa-onnx/c-api"
mkdir -p "$PROJECT_DIR/dist"

LOG_FILE="$PROJECT_DIR/dist/build_ipa.log"
exec > >(tee -a "$LOG_FILE") 2>&1

echo "=========================================================="
echo "  OfflineTranslator iOS arm64 极速预编译框架组装打包流水线"
echo "=========================================================="

# 1. 下载官方预编译 sherpa-onnx v2.0.4 + onnxruntime v1.28.2 iOS 静态 XCFramework (免 25 分钟 C++ 编译)
if [ ! -d "$PROJECT_DIR/Frameworks/sherpa-onnx.xcframework" ]; then
    echo "[1/4] 正在拉取官方预编译 sherpa-onnx v2.0.4 iOS 静态框架..."
    rm -rf /tmp/sherpa_xcf
    mkdir -p /tmp/sherpa_xcf
    curl -fL --retry 3 -o /tmp/sherpa_xcf/sherpa.zip \
        "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip"
    unzip -q /tmp/sherpa_xcf/sherpa.zip -d /tmp/sherpa_xcf
    FOUND_SHERPA="$(find /tmp/sherpa_xcf -name "sherpa-onnx.xcframework" -type d | head -n 1)"
    cp -R "$FOUND_SHERPA" "$PROJECT_DIR/Frameworks/sherpa-onnx.xcframework"
fi

if [ ! -d "$PROJECT_DIR/Frameworks/onnxruntime.xcframework" ]; then
    echo "[1.5/4] 正在拉取官方预编译 onnxruntime 1.28.2 iOS 静态框架..."
    rm -rf /tmp/ort_xcf
    mkdir -p /tmp/ort_xcf
    curl -fL --retry 3 -o /tmp/ort_xcf/ort.zip \
        "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip"
    unzip -q /tmp/ort_xcf/ort.zip -d /tmp/ort_xcf
    FOUND_ORT="$(find /tmp/ort_xcf -name "onnxruntime.xcframework" -type d | head -n 1)"
    cp -R "$FOUND_ORT" "$PROJECT_DIR/Frameworks/onnxruntime.xcframework"
fi

# 2. 下载官方预编译 llama.cpp b13304 Apple XCFramework (含 Metal 内嵌加速)
if [ ! -d "$PROJECT_DIR/Frameworks/llama.xcframework" ]; then
    echo "[2/4] 正在拉取官方预编译 llama.cpp b13304 iOS 框架..."
    rm -rf /tmp/llama_xcf
    mkdir -p /tmp/llama_xcf
    curl -fL --retry 3 -o /tmp/llama_xcf/llama.zip \
        "https://github.com/ggml-org/llama.cpp/releases/download/b13304/llama-b13304-xcframework.zip"
    unzip -q /tmp/llama_xcf/llama.zip -d /tmp/llama_xcf
    FOUND_LLAMA="$(find /tmp/llama_xcf -name "llama.xcframework" -type d | head -n 1)"
    cp -R "$FOUND_LLAMA" "$PROJECT_DIR/Frameworks/llama.xcframework"
fi

# 同步拷贝 C API 头文件至固定 include 目录，确保头文件搜索 100% 命中
CAPI_HDR="$(find "$PROJECT_DIR/Frameworks/sherpa-onnx.xcframework" -name "c-api.h" -type f | head -n 1)"
if [ -n "$CAPI_HDR" ]; then
    cp "$CAPI_HDR" "$PROJECT_DIR/Sources/Bridge/include/sherpa-onnx/c-api/c-api.h"
else
    curl -fsSL "https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/sherpa-onnx/c-api/c-api.h" \
        -o "$PROJECT_DIR/Sources/Bridge/include/sherpa-onnx/c-api/c-api.h"
fi

LLAMA_HDR_DIR="$(find "$PROJECT_DIR/Frameworks/llama.xcframework/ios-arm64" -name "Headers" -type d | head -n 1)"
if [ -n "$LLAMA_HDR_DIR" ]; then
    cp -R "$LLAMA_HDR_DIR"/* "$PROJECT_DIR/Sources/Bridge/include/"
fi

# 3. 极速安装预编译 XcodeGen 并编译真机 arm64 Release 应用
echo "[3/4] 正在生成 Xcode 工程并编译 OfflineTranslator.app..."
if command -v xcodegen >/dev/null 2>&1; then
    XCODEGEN_BIN="xcodegen"
else
    rm -rf /tmp/xcodegen_bin
    mkdir -p /tmp/xcodegen_bin
    curl -fL --retry 3 -o /tmp/xcodegen_bin/xcodegen.zip \
        "https://github.com/yonaskolb/XcodeGen/releases/latest/download/xcodegen.zip"
    unzip -q /tmp/xcodegen_bin/xcodegen.zip -d /tmp/xcodegen_bin
    XCODEGEN_BIN="$(find /tmp/xcodegen_bin -name "xcodegen" -type f | head -n 1)"
    chmod +x "$XCODEGEN_BIN"
fi

"$XCODEGEN_BIN" generate

rm -rf "$PROJECT_DIR/build_derived"
xcodebuild \
    -project "$PROJECT_DIR/OfflineTranslator.xcodeproj" \
    -scheme OfflineTranslator \
    -configuration Release \
    -sdk iphoneos \
    -derivedDataPath "$PROJECT_DIR/build_derived" \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=NO \
    CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    AD_HOC_CODE_SIGNING_ALLOWED=YES \
    build

APP_PATH="$PROJECT_DIR/build_derived/Build/Products/Release-iphoneos/OfflineTranslator.app"
if [ ! -d "$APP_PATH" ]; then
    echo "❌ 未找到编译产物 OfflineTranslator.app"
    exit 1
fi

echo "🔍 正在严格校验 Info.plist 关键权限与全面屏配置..."
/usr/libexec/PlistBuddy -c "Print :NSMicrophoneUsageDescription" "$APP_PATH/Info.plist"
/usr/libexec/PlistBuddy -c "Print :UILaunchStoryboardName" "$APP_PATH/Info.plist"
/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP_PATH/Info.plist"

# 4. 封装供 Sideloadly / AltStore 自签使用的标准 .ipa 安装包
echo "[4/4] 正在封装 OfflineTranslator-ios-arm64.ipa..."
rm -rf "$PROJECT_DIR/Payload"
mkdir -p "$PROJECT_DIR/Payload"
cp -R "$APP_PATH" "$PROJECT_DIR/Payload/OfflineTranslator.app"

# 移除嵌入框架中可能多余的 _CodeSignature 以供 Sideloadly 干净重签
find "$PROJECT_DIR/Payload/OfflineTranslator.app" -name "_CodeSignature" -type d -exec rm -rf {} + || true
if [ -d "$PROJECT_DIR/Payload/OfflineTranslator.app/Frameworks/llama.framework" ]; then
    codesign --force --sign - "$PROJECT_DIR/Payload/OfflineTranslator.app/Frameworks/llama.framework" || true
fi
codesign --force --sign - "$PROJECT_DIR/Payload/OfflineTranslator.app" || true

IPA_OUT="$PROJECT_DIR/dist/OfflineTranslator-ios-arm64.ipa"
rm -f "$IPA_OUT"
zip -qry "$IPA_OUT" Payload
rm -rf "$PROJECT_DIR/Payload"

ls -lh "$IPA_OUT"
echo "✅ iOS 安装包构建完成: $IPA_OUT"

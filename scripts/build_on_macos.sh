#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

echo "=========================================================="
echo "  OfflineTranslator iOS arm64 (iOS 15.0+) 原生打包流水线"
echo "=========================================================="

mkdir -p "$PROJECT_DIR/Frameworks"
mkdir -p "$PROJECT_DIR/Sources/Bridge/include/sherpa-onnx/c-api"
mkdir -p "$PROJECT_DIR/dist"

# 1. 构建或复用 sherpa-onnx v2.0.4 静态 XCFramework
if [ ! -d "$PROJECT_DIR/Frameworks/sherpa-onnx.xcframework" ] || [ ! -d "$PROJECT_DIR/Frameworks/onnxruntime.xcframework" ]; then
    echo "[1/4] 正在编译 sherpa-onnx v2.0.4 iOS 静态框架..."
    rm -rf /tmp/sherpa-onnx-ios
    git clone --depth 1 --branch v2.0.4 https://github.com/k2-fsa/sherpa-onnx.git /tmp/sherpa-onnx-ios
    pushd /tmp/sherpa-onnx-ios >/dev/null
    ./build-ios.sh
    rm -rf "$PROJECT_DIR/Frameworks/sherpa-onnx.xcframework" "$PROJECT_DIR/Frameworks/onnxruntime.xcframework"
    cp -R build-ios/sherpa-onnx.xcframework "$PROJECT_DIR/Frameworks/"
    ORT_PATH="$(find build-ios -name "onnxruntime.xcframework" -type d | head -n 1)"
    if [ -z "$ORT_PATH" ]; then
        echo "❌ 未找到 onnxruntime.xcframework"
        exit 1
    fi
    cp -R "$ORT_PATH" "$PROJECT_DIR/Frameworks/"
    cp sherpa-onnx/c-api/c-api.h "$PROJECT_DIR/Sources/Bridge/include/sherpa-onnx/c-api/c-api.h"
    popd >/dev/null
else
    echo "[1/4] 命中缓存：复用已编译的 sherpa-onnx & onnxruntime XCFramework"
fi

# 2. 构建或复用 llama.cpp iOS 15.0 arm64 纯静态 XCFramework (内嵌 Metal Shader)
if [ ! -d "$PROJECT_DIR/Frameworks/llama.xcframework" ]; then
    echo "[2/4] 正在编译 llama.cpp iOS 15.0 arm64 静态框架 (Metal Embedded + Accelerate)..."
    rm -rf /tmp/llama-cpp-ios
    git clone --depth 1 https://github.com/ggml-org/llama.cpp.git /tmp/llama-cpp-ios
    pushd /tmp/llama-cpp-ios >/dev/null

    cmake -B build-ios-arm64 \
        -DCMAKE_SYSTEM_NAME=iOS \
        -DCMAKE_OSX_ARCHITECTURES=arm64 \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
        -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF \
        -DLLAMA_BUILD_TESTS=OFF \
        -DLLAMA_BUILD_EXAMPLES=OFF \
        -DLLAMA_BUILD_TOOLS=OFF \
        -DLLAMA_BUILD_SERVER=OFF \
        -DLLAMA_CURL=OFF \
        -DGGML_OPENMP=OFF \
        -DGGML_ACCELERATE=ON \
        -DGGML_METAL=ON \
        -DGGML_METAL_EMBED_LIBRARY=ON

    cmake --build build-ios-arm64 --config Release -j "$(sysctl -n hw.ncpu)"

    STATIC_LIBS=()
    while IFS= read -r lib; do
        STATIC_LIBS+=("$lib")
    done < <(find build-ios-arm64 -name "*.a" -not -path "*/CMakeFiles/*" -type f)

    if [ "${#STATIC_LIBS[@]}" -eq 0 ]; then
        echo "❌ 未找到编译生成的 llama 静态库"
        exit 1
    fi

    libtool -static -o build-ios-arm64/libllama_merged.a "${STATIC_LIBS[@]}"

    mkdir -p build-ios-arm64/merged_headers
    cp -R include/* build-ios-arm64/merged_headers/
    cp -R ggml/include/* build-ios-arm64/merged_headers/

    rm -rf "$PROJECT_DIR/Frameworks/llama.xcframework"
    xcodebuild -create-xcframework \
        -library build-ios-arm64/libllama_merged.a \
        -headers build-ios-arm64/merged_headers \
        -output "$PROJECT_DIR/Frameworks/llama.xcframework"
    popd >/dev/null
else
    echo "[2/4] 命中缓存：复用已编译的 llama.xcframework"
fi

# 3. 生成 Xcode 工程并编译真机 arm64 Release 应用
echo "[3/4] 正在生成 Xcode 工程并编译 OfflineTranslator.app..."
if ! command -v xcodegen >/dev/null 2>&1; then
    brew install xcodegen
fi

xcodegen generate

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

# 4. 封装供 Sideloadly / AltStore 自签使用的标准 .ipa 安装包
echo "[4/4] 正在封装 OfflineTranslator-ios-arm64.ipa..."
rm -rf "$PROJECT_DIR/Payload"
mkdir -p "$PROJECT_DIR/Payload"
cp -R "$APP_PATH" "$PROJECT_DIR/Payload/OfflineTranslator.app"

# 确保应用内不残留任何未签名的静态库目录，执行规范 Ad-Hoc 槽位初始化便于 Sideloadly 重签
rm -rf "$PROJECT_DIR/Payload/OfflineTranslator.app/Frameworks"
codesign --force --deep --sign - "$PROJECT_DIR/Payload/OfflineTranslator.app" || true

IPA_OUT="$PROJECT_DIR/dist/OfflineTranslator-ios-arm64.ipa"
rm -f "$IPA_OUT"
zip -qry "$IPA_OUT" Payload
rm -rf "$PROJECT_DIR/Payload"

ls -lh "$IPA_OUT"
echo "✅ iOS 安装包构建完成: $IPA_OUT"

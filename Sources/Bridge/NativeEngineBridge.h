#ifndef NativeEngineBridge_h
#define NativeEngineBridge_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// ==================== 1. iOS 4GB 机型防 Jetsam 闪退内存监控 ====================

/// 设备总物理内存（字节）
uint64_t ot_get_physical_ram_bytes(void);

/// 当前进程距离 iOS Jetsam 强杀线剩余的可用安全内存（字节，基于 os_proc_available_memory）
uint64_t ot_get_available_memory_bytes(void);

/// 是否为 <= 4GB 内存机型（如 iPhone 13 标准版 / 12 / 11 / XR / SE）
bool ot_is_low_ram_device(void);

/// 收到系统内存警告或后台切换时主动回收缓存引擎内存（aggressive=1 时连同 ASR 一并释放，下次说话自动毫秒级按需重载）
void ot_trim_memory(int32_t aggressive);

/// 释放所有原生推理引擎
void ot_release_all_engines(void);

// ==================== 2. 64KB 极低内存流式 ZIP 模型包解压 ====================

typedef void (*ot_zip_progress_cb)(int32_t currentIndex, int32_t totalEntries, const char * _Nonnull entryName, void * _Nullable userData);

/// 基于系统 zlib 的 64KB 固定缓冲流式解压（解压 1.85GB 模型包峰值内存 < 1MB，绝不触发 4GB iPhone OOM）
bool ot_extract_zip_streaming(
    const char * _Nonnull zipFilePath,
    const char * _Nonnull destinationDir,
    ot_zip_progress_cb _Nullable progressCb,
    void * _Nullable userData,
    char * _Nullable errorBuf,
    size_t errorBufLen
);

// ==================== 3. Sherpa-ONNX 离线语音识别 (SenseVoice + GTCRN 降噪) ====================

bool ot_asr_ensure_loaded(
    const char * _Nonnull senseVoiceModelPath,
    const char * _Nonnull tokensPath,
    const char * _Nullable gtcrnDenoiserPath,
    int32_t numThreads
);

/// 执行 16kHz 单声道 Float32 离线语音识别（返回 UTF-8 字符串，调用方需使用 ot_free_cstring 释放）
char * _Nullable ot_asr_transcribe(
    const float * _Nonnull samples16k,
    int32_t sampleCount,
    bool enableNeuralDenoise
);

void ot_free_cstring(char * _Nullable str);

// ==================== 4. Llama.cpp 离线流式直译 (Qwen2.5-1.5B + 前缀 KV 缓存) ====================

/// preferMetalMode: 0 = 自动防闪退 (<=4GB 机型纯 Clean mmap + AMX, >=6GB 机型启用 Metal), 1 = 强制纯 mmap 省内存, 2 = 强制尝试 Metal GPU
bool ot_llama_ensure_loaded(
    const char * _Nonnull ggufPath,
    int32_t numThreads,
    int32_t preferMetalMode
);

/// 流式回调：返回 false 表示立即中断生成
typedef bool (*ot_llama_stream_cb)(const char * _Nonnull partialUtf8, void * _Nullable userData);

/// 执行流式翻译（返回完整 UTF-8 译文，调用方需使用 ot_free_cstring 释放）
char * _Nullable ot_llama_translate(
    const char * _Nonnull promptUtf8,
    int32_t maxGenTokens,
    ot_llama_stream_cb _Nullable streamCb,
    void * _Nullable userData
);

// ==================== 5. Sherpa-ONNX 双核真人女声合成 (Kokoro + Supertonic-3) ====================

typedef struct {
    float * _Nullable samples;
    int32_t sampleCount;
    int32_t sampleRate;
} OtGeneratedPcm;

bool ot_tts_synthesize_kokoro(
    const char * _Nonnull kokoroDir,
    const char * _Nonnull textUtf8,
    int32_t speakerId,
    float speed,
    int32_t numThreads,
    OtGeneratedPcm * _Nonnull outPcm
);

bool ot_tts_synthesize_supertonic(
    const char * _Nonnull supertonicDir,
    const char * _Nonnull textUtf8,
    const char * _Nonnull langCode,
    int32_t speakerId,
    float speed,
    int32_t numThreads,
    OtGeneratedPcm * _Nonnull outPcm
);

void ot_free_generated_pcm(OtGeneratedPcm * _Nonnull pcm);

// ==================== 6. 纯 C AudioQueue 16kHz 零异常麦克风采集 (根治 AVAudioEngine installTap 闪退) ====================

typedef void (*ot_mic_pcm_cb)(const float * _Nonnull samples16k, int32_t sampleCount, void * _Nullable userData);

/// 启动硬件级 16000Hz 单声道麦克风采集（纯 C OSStatus 错误码返回，永不抛出 Objective-C NSException 导致闪退）
bool ot_mic_start(
    ot_mic_pcm_cb _Nonnull pcmCallback,
    void * _Nullable userData,
    char * _Nullable errorBuf,
    size_t errorBufLen
);

/// 停止并释放麦克风采集队列
void ot_mic_stop(void);

#ifdef __cplusplus
}
#endif

#endif /* NativeEngineBridge_h */

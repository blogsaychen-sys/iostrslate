#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include "NativeEngineBridge.h"

#include <os/proc.h>
#include <sys/stat.h>
#include <zlib.h>

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <type_traits>
#include <vector>

#include "sherpa-onnx/c-api/c-api.h"

#if __has_include(<llama/llama.h>)
#include <llama/llama.h>
#else
#include "llama.h"
#endif

namespace {

// ==================== C++17 编译期结构体兼容萃取 ====================

template <typename T, typename = void>
struct has_load_mode : std::false_type {};
template <typename T>
struct has_load_mode<T, std::void_t<decltype(std::declval<T>().load_mode)>> : std::true_type {};

template <typename T, typename = void>
struct has_use_mmap : std::false_type {};
template <typename T>
struct has_use_mmap<T, std::void_t<decltype(std::declval<T>().use_mmap)>> : std::true_type {};

template <typename T, typename = void>
struct has_use_mlock : std::false_type {};
template <typename T>
struct has_use_mlock<T, std::void_t<decltype(std::declval<T>().use_mlock)>> : std::true_type {};

template <typename T, typename = void>
struct has_use_extra_bufts : std::false_type {};
template <typename T>
struct has_use_extra_bufts<T, std::void_t<decltype(std::declval<T>().use_extra_bufts)>> : std::true_type {};

template <typename T>
void configure_model_mmap_params(T & mparams, bool enableExtraBufts) {
    if constexpr (has_load_mode<T>::value) {
        // 1 == LLAMA_LOAD_MODE_MMAP (Clean File-Backed mmap，不占 iOS Jetsam 脏内存配额)
        mparams.load_mode = static_cast<decltype(mparams.load_mode)>(1);
    }
    if constexpr (has_use_mmap<T>::value) {
        mparams.use_mmap = true;
    }
    if constexpr (has_use_mlock<T>::value) {
        mparams.use_mlock = false;
    }
    if constexpr (has_use_extra_bufts<T>::value) {
        mparams.use_extra_bufts = enableExtraBufts;
    }
}

template <typename T, typename = void>
struct has_flash_attn_type : std::false_type {};
template <typename T>
struct has_flash_attn_type<T, std::void_t<decltype(std::declval<T>().flash_attn_type)>> : std::true_type {};

template <typename T, typename = void>
struct has_flash_attn_bool : std::false_type {};
template <typename T>
struct has_flash_attn_bool<T, std::void_t<decltype(std::declval<T>().flash_attn)>> : std::true_type {};

template <typename T, typename = void>
struct has_op_offload : std::false_type {};
template <typename T>
struct has_op_offload<T, std::void_t<decltype(std::declval<T>().op_offload)>> : std::true_type {};

template <typename T>
void configure_ctx_flash_attn(T & cparams, bool enableGpuOffload) {
    if constexpr (has_flash_attn_type<T>::value) {
        // 1 == LLAMA_FLASH_ATTN_TYPE_ENABLED
        cparams.flash_attn_type = static_cast<decltype(cparams.flash_attn_type)>(1);
    } else if constexpr (has_flash_attn_bool<T>::value) {
        cparams.flash_attn = true;
    }
    if constexpr (has_op_offload<T>::value) {
        cparams.op_offload = enableGpuOffload;
    }
}

template <typename Fn>
auto init_penalties_compat(Fn fn, int32_t n_vocab, int32_t last_n, float repeat, float freq, float present)
    -> decltype(fn(n_vocab, last_n, repeat, freq, present)) {
    return fn(n_vocab, last_n, repeat, freq, present);
}

template <typename Fn>
auto init_penalties_compat(Fn fn, int32_t /*n_vocab*/, int32_t last_n, float repeat, float freq, float present)
    -> decltype(fn(last_n, repeat, freq, present)) {
    return fn(last_n, repeat, freq, present);
}

template <typename T, typename = void>
struct has_kokoro_lexicon : std::false_type {};
template <typename T>
struct has_kokoro_lexicon<T, std::void_t<decltype(std::declval<T>().lexicon)>> : std::true_type {};

template <typename T, typename = void>
struct has_kokoro_dict_dir : std::false_type {};
template <typename T>
struct has_kokoro_dict_dir<T, std::void_t<decltype(std::declval<T>().dict_dir)>> : std::true_type {};

template <typename T>
void configure_kokoro_optional_fields(T & kokoroCfg, const char * lexiconStr, const char * dictDirStr) {
    if constexpr (has_kokoro_lexicon<T>::value) {
        kokoroCfg.lexicon = lexiconStr;
    }
    if constexpr (has_kokoro_dict_dir<T>::value) {
        kokoroCfg.dict_dir = dictDirStr;
    }
}

// ==================== 全局引擎锁与实例 ====================

std::mutex g_asr_mutex;
const SherpaOnnxOfflineRecognizer * g_recognizer = nullptr;
std::string g_loaded_asr_model;
const SherpaOnnxOfflineSpeechDenoiser * g_denoiser = nullptr;
std::string g_loaded_denoiser_model;

std::mutex g_llama_mutex;
bool g_llama_backend_inited = false;
llama_model * g_llama_model = nullptr;
const llama_vocab * g_llama_vocab = nullptr;
llama_context * g_llama_ctx = nullptr;
std::string g_loaded_gguf_path;
int32_t g_loaded_metal_mode = -1;
std::vector<llama_token> g_cached_prompt;

std::mutex g_tts_mutex;
const SherpaOnnxOfflineTts * g_kokoro_tts = nullptr;
std::string g_loaded_kokoro_dir;
const SherpaOnnxOfflineTts * g_supertonic_tts = nullptr;
std::string g_loaded_supertonic_dir;

// ==================== 辅助函数 ====================

char * dup_cstr(const std::string & s) {
    char * out = static_cast<char *>(std::malloc(s.size() + 1));
    if (!out) return nullptr;
    std::memcpy(out, s.data(), s.size());
    out[s.size()] = '\0';
    return out;
}

bool file_exists_nonempty(const std::string & path, uint64_t minBytes = 1) {
    struct stat st;
    if (stat(path.c_str(), &st) != 0) return false;
    return S_ISREG(st.st_mode) && static_cast<uint64_t>(st.st_size) >= minBytes;
}

bool dir_exists(const std::string & path) {
    struct stat st;
    if (stat(path.c_str(), &st) != 0) return false;
    return S_ISDIR(st.st_mode);
}

void ensure_parent_dirs(const std::string & filePath) {
    NSString * nsPath = [NSString stringWithUTF8String:filePath.c_str()];
    if (!nsPath) return;
    NSString * parent = [nsPath stringByDeletingLastPathComponent];
    if (parent.length > 0) {
        [[NSFileManager defaultManager] createDirectoryAtPath:parent
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
    }
}

size_t valid_utf8_prefix_len(const std::vector<uint8_t> & buf) {
    size_t n = buf.size();
    if (n == 0) return 0;
    size_t i = n;
    int continuation = 0;
    while (i > 0 && continuation < 4) {
        uint8_t b = buf[i - 1];
        if ((b & 0x80) == 0x00) {
            return n;
        }
        if ((b & 0xC0) == 0xC0) {
            size_t expected = 1;
            if ((b & 0xE0) == 0xC0) expected = 2;
            else if ((b & 0xF0) == 0xE0) expected = 3;
            else if ((b & 0xF8) == 0xF0) expected = 4;
            size_t actual = n - (i - 1);
            return (actual >= expected) ? n : (i - 1);
        }
        continuation++;
        i--;
    }
    return n;
}

void release_kokoro_locked() {
    if (g_kokoro_tts != nullptr) {
        SherpaOnnxDestroyOfflineTts(g_kokoro_tts);
        g_kokoro_tts = nullptr;
    }
    g_loaded_kokoro_dir.clear();
}

void release_supertonic_locked() {
    if (g_supertonic_tts != nullptr) {
        SherpaOnnxDestroyOfflineTts(g_supertonic_tts);
        g_supertonic_tts = nullptr;
    }
    g_loaded_supertonic_dir.clear();
}

void release_asr_locked() {
    if (g_recognizer != nullptr) {
        SherpaOnnxDestroyOfflineRecognizer(g_recognizer);
        g_recognizer = nullptr;
    }
    g_loaded_asr_model.clear();
    if (g_denoiser != nullptr) {
        SherpaOnnxDestroyOfflineSpeechDenoiser(g_denoiser);
        g_denoiser = nullptr;
    }
    g_loaded_denoiser_model.clear();
}

void release_llama_locked() {
    g_cached_prompt.clear();
    if (g_llama_ctx != nullptr) {
        llama_free(g_llama_ctx);
        g_llama_ctx = nullptr;
    }
    if (g_llama_model != nullptr) {
        llama_model_free(g_llama_model);
        g_llama_model = nullptr;
    }
    g_llama_vocab = nullptr;
    g_loaded_gguf_path.clear();
    g_loaded_metal_mode = -1;
}

uint16_t read_le16(const uint8_t * p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t read_le32(const uint8_t * p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t read_le64(const uint8_t * p) {
    return static_cast<uint64_t>(read_le32(p)) |
           (static_cast<uint64_t>(read_le32(p + 4)) << 32);
}

void set_err(char * buf, size_t len, const char * msg) {
    if (!buf || len == 0) return;
    std::snprintf(buf, len, "%s", msg ? msg : "Unknown error");
}

} // namespace

// ==================== 1. 内存监控与回收 ====================

extern "C" uint64_t ot_get_physical_ram_bytes(void) {
    return static_cast<uint64_t>([NSProcessInfo processInfo].physicalMemory);
}

extern "C" uint64_t ot_get_available_memory_bytes(void) {
    size_t avail = os_proc_available_memory();
    return static_cast<uint64_t>(avail);
}

extern "C" bool ot_is_low_ram_device(void) {
    // <= 4.6 GB 物理内存判定为 4GB 及以下机型（iPhone 13 标准版 / 12 / 11 / XR / SE）
    const uint64_t threshold = 4600ULL * 1024ULL * 1024ULL;
    return ot_get_physical_ram_bytes() <= threshold;
}

extern "C" void ot_trim_memory(int32_t aggressive) {
    {
        std::lock_guard<std::mutex> lock(g_tts_mutex);
        release_kokoro_locked();
        release_supertonic_locked();
    }
    if (aggressive > 0) {
        std::lock_guard<std::mutex> lock(g_asr_mutex);
        release_asr_locked();
    }
}

extern "C" void ot_release_all_engines(void) {
    ot_trim_memory(1);
    std::lock_guard<std::mutex> lock(g_llama_mutex);
    release_llama_locked();
}

// ==================== 2. 64KB 极低内存流式 ZIP 模型包解压 ====================

extern "C" bool ot_extract_zip_streaming(
    const char * zipFilePath,
    const char * destinationDir,
    ot_zip_progress_cb progressCb,
    void * userData,
    char * errorBuf,
    size_t errorBufLen
) {
    if (!zipFilePath || !destinationDir) {
        set_err(errorBuf, errorBufLen, "无效的 ZIP 路径参数");
        return false;
    }

    FILE * fp = std::fopen(zipFilePath, "rb");
    if (!fp) {
        set_err(errorBuf, errorBufLen, "无法打开 ZIP 模型压缩包");
        return false;
    }

    if (fseeko(fp, 0, SEEK_END) != 0) {
        std::fclose(fp);
        set_err(errorBuf, errorBufLen, "无法定位 ZIP 文件末尾");
        return false;
    }
    off_t fileSize = ftello(fp);
    if (fileSize < 22) {
        std::fclose(fp);
        set_err(errorBuf, errorBufLen, "ZIP 文件损坏或体积过小");
        return false;
    }

    // 从文件末尾向前扫描 End of Central Directory (0x06054b50)
    off_t searchLen = std::min<off_t>(fileSize, 65558);
    std::vector<uint8_t> tailBuf(static_cast<size_t>(searchLen));
    if (fseeko(fp, fileSize - searchLen, SEEK_SET) != 0 ||
        std::fread(tailBuf.data(), 1, tailBuf.size(), fp) != tailBuf.size()) {
        std::fclose(fp);
        set_err(errorBuf, errorBufLen, "读取 ZIP 中央目录索引失败");
        return false;
    }

    int64_t eocdPosInTail = -1;
    for (int64_t i = static_cast<int64_t>(tailBuf.size()) - 22; i >= 0; --i) {
        if (read_le32(&tailBuf[static_cast<size_t>(i)]) == 0x06054b50U) {
            eocdPosInTail = i;
            break;
        }
    }
    if (eocdPosInTail < 0) {
        std::fclose(fp);
        set_err(errorBuf, errorBufLen, "未找到有效的 ZIP 中央目录签名");
        return false;
    }

    const uint8_t * eocd = &tailBuf[static_cast<size_t>(eocdPosInTail)];
    uint64_t totalEntries = read_le16(eocd + 10);
    uint64_t cdSize = read_le32(eocd + 12);
    uint64_t cdOffset = read_le32(eocd + 16);

    // 兼容 ZIP64 End of Central Directory Locator (0x07064b50)
    if (eocdPosInTail >= 20 && read_le32(eocd - 20) == 0x07064b50U) {
        uint64_t zip64EocdOffset = read_le64(eocd - 12);
        uint8_t z64Hdr[56];
        if (fseeko(fp, static_cast<off_t>(zip64EocdOffset), SEEK_SET) == 0 &&
            std::fread(z64Hdr, 1, sizeof(z64Hdr), fp) == sizeof(z64Hdr) &&
            read_le32(z64Hdr) == 0x06064b50U) {
            totalEntries = read_le64(z64Hdr + 32);
            cdSize = read_le64(z64Hdr + 40);
            cdOffset = read_le64(z64Hdr + 48);
        }
    }

    struct ZipEntryMeta {
        std::string name;
        uint16_t method;
        uint64_t compSize;
        uint64_t uncompSize;
        uint64_t localHeaderOffset;
    };

    std::vector<ZipEntryMeta> entries;
    entries.reserve(static_cast<size_t>(std::min<uint64_t>(totalEntries, 4096)));

    if (fseeko(fp, static_cast<off_t>(cdOffset), SEEK_SET) != 0) {
        std::fclose(fp);
        set_err(errorBuf, errorBufLen, "无法跳转至 ZIP 中央目录");
        return false;
    }

    uint64_t cdBytesRead = 0;
    while (cdBytesRead < cdSize && entries.size() < totalEntries) {
        uint8_t cdfh[46];
        if (std::fread(cdfh, 1, sizeof(cdfh), fp) != sizeof(cdfh)) break;
        if (read_le32(cdfh) != 0x02014b50U) break;

        uint16_t method = read_le16(cdfh + 10);
        uint64_t compSize = read_le32(cdfh + 20);
        uint64_t uncompSize = read_le32(cdfh + 24);
        uint16_t nameLen = read_le16(cdfh + 28);
        uint16_t extraLen = read_le16(cdfh + 30);
        uint16_t commentLen = read_le16(cdfh + 32);
        uint64_t localOffset = read_le32(cdfh + 42);

        std::string entryName(nameLen, '\0');
        if (nameLen > 0 && std::fread(&entryName[0], 1, nameLen, fp) != nameLen) break;

        if (extraLen > 0) {
            std::vector<uint8_t> extra(extraLen);
            if (std::fread(extra.data(), 1, extraLen, fp) != extraLen) break;
            size_t pos = 0;
            while (pos + 4 <= extraLen) {
                uint16_t hdrId = read_le16(&extra[pos]);
                uint16_t dataSz = read_le16(&extra[pos + 2]);
                pos += 4;
                if (hdrId == 0x0001 && pos + dataSz <= extraLen) {
                    size_t zpos = pos;
                    if (uncompSize == 0xFFFFFFFFULL && zpos + 8 <= pos + dataSz) {
                        uncompSize = read_le64(&extra[zpos]);
                        zpos += 8;
                    }
                    if (compSize == 0xFFFFFFFFULL && zpos + 8 <= pos + dataSz) {
                        compSize = read_le64(&extra[zpos]);
                        zpos += 8;
                    }
                    if (localOffset == 0xFFFFFFFFULL && zpos + 8 <= pos + dataSz) {
                        localOffset = read_le64(&extra[zpos]);
                        zpos += 8;
                    }
                }
                pos += dataSz;
            }
        }

        if (commentLen > 0) {
            fseeko(fp, commentLen, SEEK_CUR);
        }

        cdBytesRead += 46ULL + nameLen + extraLen + commentLen;

        // 统一斜杠并防御路径穿越
        std::replace(entryName.begin(), entryName.end(), '\\', '/');
        while (!entryName.empty() && entryName.front() == '/') {
            entryName.erase(entryName.begin());
        }
        if (entryName.empty() || entryName.back() == '/' || entryName.find("..") != std::string::npos) {
            continue;
        }
        // 若目标已是 models 目录且压缩包内自带顶层 models/ 前缀，自动剥离避免双层嵌套
        std::string destStr(destinationDir);
        if (destStr.size() >= 6 &&
            destStr.compare(destStr.size() - 6, 6, "models") == 0 &&
            entryName.compare(0, 7, "models/") == 0) {
            entryName = entryName.substr(7);
        }
        if (entryName.empty()) continue;

        entries.push_back({entryName, method, compSize, uncompSize, localOffset});
    }

    const size_t kChunkSize = 65536; // 64KB 恒定内存缓冲
    std::vector<uint8_t> inBuf(kChunkSize);
    std::vector<uint8_t> outBuf(kChunkSize);
    std::string destBase(destinationDir);
    if (!destBase.empty() && destBase.back() == '/') {
        destBase.pop_back();
    }

    int32_t totalCount = static_cast<int32_t>(entries.size());
    for (int32_t idx = 0; idx < totalCount; ++idx) {
        const auto & item = entries[static_cast<size_t>(idx)];
        if (progressCb) {
            progressCb(idx + 1, totalCount, item.name.c_str(), userData);
        }

        std::string outPath = destBase + "/" + item.name;
        if (item.uncompSize > 0 && file_exists_nonempty(outPath, item.uncompSize)) {
            continue;
        }

        if (fseeko(fp, static_cast<off_t>(item.localHeaderOffset), SEEK_SET) != 0) {
            std::fclose(fp);
            set_err(errorBuf, errorBufLen, "定位 ZIP 数据块失败");
            return false;
        }

        uint8_t lfh[30];
        if (std::fread(lfh, 1, sizeof(lfh), fp) != sizeof(lfh) || read_le32(lfh) != 0x04034b50U) {
            std::fclose(fp);
            set_err(errorBuf, errorBufLen, "ZIP 本地文件头校验失败");
            return false;
        }
        uint16_t lfhNameLen = read_le16(lfh + 26);
        uint16_t lfhExtraLen = read_le16(lfh + 28);
        if (fseeko(fp, static_cast<off_t>(lfhNameLen + lfhExtraLen), SEEK_CUR) != 0) {
            std::fclose(fp);
            set_err(errorBuf, errorBufLen, "跳过 ZIP 文件头扩展区失败");
            return false;
        }

        ensure_parent_dirs(outPath);
        std::string tmpPath = outPath + ".extracting";
        FILE * outFp = std::fopen(tmpPath.c_str(), "wb");
        if (!outFp) {
            std::fclose(fp);
            set_err(errorBuf, errorBufLen, "创建目标模型文件失败，请检查手机剩余存储空间");
            return false;
        }

        bool entryOk = true;
        uint64_t remaining = item.compSize;

        if (item.method == 0) {
            // Store (无压缩直接流式写出)
            while (remaining > 0) {
                size_t toRead = static_cast<size_t>(std::min<uint64_t>(remaining, kChunkSize));
                size_t got = std::fread(inBuf.data(), 1, toRead, fp);
                if (got == 0) {
                    entryOk = false;
                    break;
                }
                if (std::fwrite(inBuf.data(), 1, got, outFp) != got) {
                    entryOk = false;
                    break;
                }
                remaining -= got;
            }
        } else if (item.method == 8) {
            // Deflate (zlib 流式解压)
            z_stream strm;
            std::memset(&strm, 0, sizeof(strm));
            if (inflateInit2(&strm, -MAX_WBITS) != Z_OK) {
                std::fclose(outFp);
                std::remove(tmpPath.c_str());
                std::fclose(fp);
                set_err(errorBuf, errorBufLen, "初始化 zlib 解压流失败");
                return false;
            }

            while (remaining > 0) {
                size_t toRead = static_cast<size_t>(std::min<uint64_t>(remaining, kChunkSize));
                size_t got = std::fread(inBuf.data(), 1, toRead, fp);
                if (got == 0) {
                    entryOk = false;
                    break;
                }
                remaining -= got;

                strm.avail_in = static_cast<uInt>(got);
                strm.next_in = inBuf.data();

                while (strm.avail_in > 0) {
                    strm.avail_out = static_cast<uInt>(kChunkSize);
                    strm.next_out = outBuf.data();
                    int zret = inflate(&strm, Z_NO_FLUSH);
                    if (zret == Z_NEED_DICT || zret == Z_DATA_ERROR || zret == Z_MEM_ERROR) {
                        entryOk = false;
                        break;
                    }
                    size_t have = kChunkSize - strm.avail_out;
                    if (have > 0 && std::fwrite(outBuf.data(), 1, have, outFp) != have) {
                        entryOk = false;
                        break;
                    }
                    if (zret == Z_STREAM_END) {
                        break;
                    }
                }
                if (!entryOk) break;
            }
            inflateEnd(&strm);
        } else {
            entryOk = false;
            set_err(errorBuf, errorBufLen, "遇到不支持的 ZIP 压缩算法（仅支持 Store/Deflate）");
        }

        std::fclose(outFp);
        if (!entryOk) {
            std::remove(tmpPath.c_str());
            std::fclose(fp);
            if (errorBuf && errorBufLen > 0 && errorBuf[0] == '\0') {
                set_err(errorBuf, errorBufLen, "解压模型文件时发生写入错误，请检查存储空间");
            }
            return false;
        }

        std::remove(outPath.c_str());
        if (std::rename(tmpPath.c_str(), outPath.c_str()) != 0) {
            std::remove(tmpPath.c_str());
            std::fclose(fp);
            set_err(errorBuf, errorBufLen, "重命名解压后的模型文件失败");
            return false;
        }
    }

    std::fclose(fp);
    return true;
}

// ==================== 3. Sherpa-ONNX 离线语音识别 + GTCRN 降噪 ====================

extern "C" bool ot_asr_ensure_loaded(
    const char * senseVoiceModelPath,
    const char * tokensPath,
    const char * gtcrnDenoiserPath,
    int32_t numThreads
) {
    if (!senseVoiceModelPath || !tokensPath) return false;
    std::string modelStr(senseVoiceModelPath);
    std::string tokensStr(tokensPath);
    if (!file_exists_nonempty(modelStr, 1024 * 1024) || !file_exists_nonempty(tokensStr, 512)) {
        return false;
    }

    int32_t threads = std::max(2, std::min(4, numThreads));
    std::lock_guard<std::mutex> lock(g_asr_mutex);

    if (gtcrnDenoiserPath && gtcrnDenoiserPath[0] != '\0') {
        std::string denStr(gtcrnDenoiserPath);
        if (file_exists_nonempty(denStr, 100 * 1024) &&
            (g_denoiser == nullptr || g_loaded_denoiser_model != denStr)) {
            if (g_denoiser != nullptr) {
                SherpaOnnxDestroyOfflineSpeechDenoiser(g_denoiser);
                g_denoiser = nullptr;
            }
            SherpaOnnxOfflineSpeechDenoiserConfig denCfg;
            std::memset(&denCfg, 0, sizeof(denCfg));
            denCfg.model.gtcrn.model = denStr.c_str();
            denCfg.model.num_threads = std::min(2, threads);
            denCfg.model.debug = 0;
            denCfg.model.provider = "cpu";
            g_denoiser = SherpaOnnxCreateOfflineSpeechDenoiser(&denCfg);
            g_loaded_denoiser_model = g_denoiser ? denStr : "";
        }
    }

    if (g_recognizer != nullptr && g_loaded_asr_model == modelStr) {
        return true;
    }

    if (g_recognizer != nullptr) {
        SherpaOnnxDestroyOfflineRecognizer(g_recognizer);
        g_recognizer = nullptr;
    }

    // 4GB 低内存机型保护：若加载 ASR 前可用额度紧张，先释放空闲 TTS 腾出内存
    if (ot_is_low_ram_device() && ot_get_available_memory_bytes() < (420ULL * 1024ULL * 1024ULL)) {
        std::lock_guard<std::mutex> ttsLock(g_tts_mutex);
        release_kokoro_locked();
        release_supertonic_locked();
    }

    SherpaOnnxOfflineRecognizerConfig cfg;
    std::memset(&cfg, 0, sizeof(cfg));
    cfg.feat_config.sample_rate = 16000;
    cfg.feat_config.feature_dim = 80;
    cfg.model_config.sense_voice.model = modelStr.c_str();
    cfg.model_config.sense_voice.language = "auto";
    cfg.model_config.sense_voice.use_itn = 1;
    cfg.model_config.tokens = tokensStr.c_str();
    cfg.model_config.num_threads = threads;
    cfg.model_config.debug = 0;
    cfg.model_config.provider = "cpu";
    cfg.decoding_method = "greedy_search";

    g_recognizer = SherpaOnnxCreateOfflineRecognizer(&cfg);
    if (!g_recognizer) {
        g_loaded_asr_model.clear();
        return false;
    }
    g_loaded_asr_model = modelStr;
    return true;
}

extern "C" char * ot_asr_transcribe(
    const float * samples16k,
    int32_t sampleCount,
    bool enableNeuralDenoise
) {
    if (!samples16k || sampleCount < 3200) {
        return dup_cstr("");
    }

    std::lock_guard<std::mutex> lock(g_asr_mutex);
    if (!g_recognizer) {
        return dup_cstr("");
    }

    const float * speechPtr = samples16k;
    int32_t speechLen = sampleCount;
    const SherpaOnnxDenoisedAudio * denoised = nullptr;

    if (enableNeuralDenoise && g_denoiser != nullptr && sampleCount <= 16000 * 24) {
        denoised = SherpaOnnxOfflineSpeechDenoiserRun(g_denoiser, samples16k, sampleCount, 16000);
        if (denoised != nullptr && denoised->samples != nullptr && denoised->n > 0) {
            speechPtr = denoised->samples;
            speechLen = denoised->n;
        }
    }

    // 90ms 首尾静音保护垫，防吞首尾音素
    const int32_t pad = (16000 * 90) / 1000;
    std::vector<float> padded(static_cast<size_t>(speechLen + pad * 2), 0.0f);
    std::memcpy(padded.data() + pad, speechPtr, static_cast<size_t>(speechLen) * sizeof(float));

    if (denoised != nullptr) {
        SherpaOnnxDestroyDenoisedAudio(denoised);
        denoised = nullptr;
    }

    const SherpaOnnxOfflineStream * stream = SherpaOnnxCreateOfflineStream(g_recognizer);
    if (!stream) {
        return dup_cstr("");
    }

    SherpaOnnxAcceptWaveformOffline(stream, 16000, padded.data(), static_cast<int32_t>(padded.size()));
    SherpaOnnxDecodeOfflineStream(g_recognizer, stream);

    const SherpaOnnxOfflineRecognizerResult * res = SherpaOnnxGetOfflineStreamResult(stream);
    std::string text = (res != nullptr && res->text != nullptr) ? std::string(res->text) : "";

    if (res != nullptr) {
        SherpaOnnxDestroyOfflineRecognizerResult(res);
    }
    SherpaOnnxDestroyOfflineStream(stream);

    return dup_cstr(text);
}

extern "C" void ot_free_cstring(char * str) {
    if (str) {
        std::free(str);
    }
}

// ==================== 4. Llama.cpp 离线流式直译 (4GB iPhone 纯 Clean mmap 防闪退) ====================

extern "C" bool ot_llama_ensure_loaded(
    const char * ggufPath,
    int32_t numThreads,
    int32_t preferMetalMode
) {
    if (!ggufPath || ggufPath[0] == '\0') return false;
    std::string pathStr(ggufPath);
    if (!file_exists_nonempty(pathStr, 50ULL * 1024ULL * 1024ULL)) {
        return false;
    }

    std::lock_guard<std::mutex> lock(g_llama_mutex);
    if (g_llama_model != nullptr && g_llama_ctx != nullptr &&
        g_loaded_gguf_path == pathStr && g_loaded_metal_mode == preferMetalMode) {
        return true;
    }

    release_llama_locked();

    if (!g_llama_backend_inited) {
        llama_backend_init();
        g_llama_backend_inited = true;
    }

    bool lowRam = ot_is_low_ram_device();
    uint64_t availBytes = ot_get_available_memory_bytes();

    // 决定是否启用 Metal GPU 卸载：
    // - 4GB 及以下 iPhone (iPhone 13 / 12 / 11)：默认使用 n_gpu_layers = 0 + Clean File-Backed mmap + Apple AMX，
    //   1.04GB 权重作为操作系统 Clean 文件页按需映射，不计入 Jetsam 脏内存上限（仅占 ~80MB Dirty RAM，彻底根治 OOM 闪退！）
    // - 6GB / 8GB 机型或用户显式强制且剩余可用内存 > 1.45GB 时，启用 Metal GPU 加速。
    bool useMetal = false;
    if (preferMetalMode == 2) {
        useMetal = (availBytes > 1350ULL * 1024ULL * 1024ULL);
    } else if (preferMetalMode == 0) {
        useMetal = (!lowRam && availBytes > 1500ULL * 1024ULL * 1024ULL);
    }

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = useMetal ? 99 : 0;
    // 4GB 机型严禁开启 use_extra_bufts（避免在堆内存中拷贝重排一份 1GB 脏页权重）
    configure_model_mmap_params(mparams, !lowRam && !useMetal);

    g_llama_model = llama_model_load_from_file(pathStr.c_str(), mparams);
    if (!g_llama_model && useMetal) {
        // Metal 显存不足时自动无缝回退至纯 Clean mmap 模式
        useMetal = false;
        mparams.n_gpu_layers = 0;
        configure_model_mmap_params(mparams, false);
        g_llama_model = llama_model_load_from_file(pathStr.c_str(), mparams);
    }
    if (!g_llama_model) {
        return false;
    }

    g_llama_vocab = llama_model_get_vocab(g_llama_model);

    int32_t threads = std::max(2, std::min(lowRam ? 4 : 6, numThreads));
    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = lowRam ? 384 : 512;
    cparams.n_batch = lowRam ? 384 : 512;
    cparams.n_ubatch = lowRam ? 256 : 512;
    cparams.n_threads = threads;
    cparams.n_threads_batch = threads;
    cparams.offload_kqv = useMetal;
    cparams.no_perf = true;
    configure_ctx_flash_attn(cparams, useMetal);

    g_llama_ctx = llama_init_from_model(g_llama_model, cparams);
    if (!g_llama_ctx) {
        llama_model_free(g_llama_model);
        g_llama_model = nullptr;
        g_llama_vocab = nullptr;
        return false;
    }

    g_loaded_gguf_path = pathStr;
    g_loaded_metal_mode = preferMetalMode;
    return true;
}

extern "C" char * ot_llama_translate(
    const char * promptUtf8,
    int32_t maxGenTokens,
    ot_llama_stream_cb streamCb,
    void * userData
) {
    if (!promptUtf8 || promptUtf8[0] == '\0') {
        return dup_cstr("");
    }

    std::lock_guard<std::mutex> lock(g_llama_mutex);
    if (!g_llama_ctx || !g_llama_model || !g_llama_vocab) {
        return dup_cstr("");
    }

    int32_t promptLen = static_cast<int32_t>(std::strlen(promptUtf8));
    int32_t maxPromptTokens = promptLen + 32;
    std::vector<llama_token> tokens(static_cast<size_t>(maxPromptTokens));

    int32_t nPrompt = llama_tokenize(
        g_llama_vocab,
        promptUtf8,
        promptLen,
        tokens.data(),
        maxPromptTokens,
        true,
        true
    );
    if (nPrompt < 0) {
        maxPromptTokens = -nPrompt + 8;
        tokens.resize(static_cast<size_t>(maxPromptTokens));
        nPrompt = llama_tokenize(
            g_llama_vocab,
            promptUtf8,
            promptLen,
            tokens.data(),
            maxPromptTokens,
            true,
            true
        );
    }
    if (nPrompt <= 0) {
        return dup_cstr("");
    }

    int32_t maxCtxPrompt = ot_is_low_ram_device() ? 272 : 384;
    if (nPrompt > maxCtxPrompt) {
        nPrompt = maxCtxPrompt;
    }

    // 跨句静态系统提示词 + One-Shot 锚点前缀 KV Cache 增量复用
    llama_memory_t mem = llama_get_memory(g_llama_ctx);
    size_t commonPrefix = 0;
    if (mem != nullptr && !g_cached_prompt.empty() && nPrompt > 1) {
        size_t maxCheck = std::min(g_cached_prompt.size(), static_cast<size_t>(nPrompt - 1));
        while (commonPrefix < maxCheck && g_cached_prompt[commonPrefix] == tokens[commonPrefix]) {
            commonPrefix++;
        }
    }

    bool needFullClear = true;
    if (mem != nullptr && commonPrefix > 0) {
        if (llama_memory_seq_rm(mem, 0, static_cast<llama_pos>(commonPrefix), -1)) {
            needFullClear = false;
        }
    }
    if (needFullClear) {
        if (mem != nullptr) {
            llama_memory_clear(mem, false);
        }
        commonPrefix = 0;
    }

    int32_t nSuffix = nPrompt - static_cast<int32_t>(commonPrefix);
    llama_batch batch = llama_batch_get_one(tokens.data() + commonPrefix, nSuffix);
    if (llama_decode(g_llama_ctx, batch) != 0) {
        if (mem != nullptr) {
            llama_memory_clear(mem, false);
        }
        commonPrefix = 0;
        batch = llama_batch_get_one(tokens.data(), nPrompt);
        if (llama_decode(g_llama_ctx, batch) != 0) {
            g_cached_prompt.clear();
            return dup_cstr("");
        }
    }

    g_cached_prompt.assign(tokens.begin(), tokens.begin() + nPrompt);

    int32_t nVocab = llama_vocab_n_tokens(g_llama_vocab);
    llama_sampler * sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
    llama_sampler_chain_add(sampler, init_penalties_compat(&llama_sampler_init_penalties, nVocab, 48, 1.06f, 0.0f, 0.0f));
    llama_sampler_chain_add(sampler, llama_sampler_init_greedy());

    std::vector<uint8_t> outBytes;
    outBytes.reserve(192);
    char pieceBuf[128];
    int32_t limit = std::max(8, std::min(144, maxGenTokens));

    for (int32_t step = 0; step < limit; ++step) {
        llama_token nextTok = llama_sampler_sample(sampler, g_llama_ctx, -1);
        if (llama_vocab_is_eog(g_llama_vocab, nextTok)) {
            break;
        }
        llama_sampler_accept(sampler, nextTok);

        int32_t pieceLen = llama_token_to_piece(g_llama_vocab, nextTok, pieceBuf, sizeof(pieceBuf), 0, false);
        bool stopOnNewline = false;
        if (pieceLen > 0 && pieceLen <= static_cast<int32_t>(sizeof(pieceBuf))) {
            for (int32_t i = 0; i < pieceLen; ++i) {
                char ch = pieceBuf[i];
                if (ch == '\n' && !outBytes.empty()) {
                    stopOnNewline = true;
                    break;
                }
                outBytes.push_back(static_cast<uint8_t>(ch));
            }

            if (streamCb != nullptr && !outBytes.empty()) {
                size_t validLen = valid_utf8_prefix_len(outBytes);
                if (validLen > 0) {
                    std::string partial(reinterpret_cast<const char *>(outBytes.data()), validLen);
                    if (!streamCb(partial.c_str(), userData)) {
                        break;
                    }
                }
            }
        }

        if (stopOnNewline) {
            break;
        }

        llama_token one = nextTok;
        llama_batch nextBatch = llama_batch_get_one(&one, 1);
        if (llama_decode(g_llama_ctx, nextBatch) != 0) {
            break;
        }
    }

    llama_sampler_free(sampler);
    size_t finalLen = valid_utf8_prefix_len(outBytes);
    std::string finalStr(reinterpret_cast<const char *>(outBytes.data()), finalLen);
    return dup_cstr(finalStr);
}

// ==================== 5. 双核真人女声合成 (4GB iPhone 互斥单驻留防 OOM) ====================

extern "C" bool ot_tts_synthesize_kokoro(
    const char * kokoroDir,
    const char * textUtf8,
    int32_t speakerId,
    float speed,
    int32_t numThreads,
    OtGeneratedPcm * outPcm
) {
    if (!outPcm) return false;
    outPcm->samples = nullptr;
    outPcm->sampleCount = 0;
    outPcm->sampleRate = 0;
    if (!kokoroDir || !textUtf8 || textUtf8[0] == '\0') return false;

    std::string dir(kokoroDir);
    std::lock_guard<std::mutex> lock(g_tts_mutex);

    // 4GB iPhone 互斥单驻留策略：加载 Kokoro 前先卸载 Supertonic，防止双 TTS 同时驻留占内存
    if (ot_is_low_ram_device() && g_supertonic_tts != nullptr) {
        release_supertonic_locked();
    }

    if (g_kokoro_tts == nullptr || g_loaded_kokoro_dir != dir) {
        release_kokoro_locked();

        std::string modelPath = dir + "/model.int8.onnx";
        bool isFp32Model = false;
        if (!file_exists_nonempty(modelPath, 10 * 1024 * 1024)) {
            modelPath = dir + "/model.onnx";
            isFp32Model = true;
        }
        std::string voicesPath = dir + "/voices.bin";
        std::string tokensPath = dir + "/tokens.txt";
        if (!file_exists_nonempty(modelPath, 10 * 1024 * 1024) ||
            !file_exists_nonempty(voicesPath, 1024 * 1024) ||
            !file_exists_nonempty(tokensPath, 100)) {
            return false;
        }

        // 若是 310MB FP32 版 Kokoro 且当前 4GB 手机剩余 Jetsam 额度 < 720MB，安全交由 iOS 原生离线女声兜底，绝不强行分配导致闪退
        uint64_t requiredMinAvail = isFp32Model ? (720ULL * 1024ULL * 1024ULL) : (280ULL * 1024ULL * 1024ULL);
        if (ot_is_low_ram_device() && ot_get_available_memory_bytes() < requiredMinAvail) {
            return false;
        }

        std::string lexicons;
        auto appendIfExists = [](std::string & target, const std::string & candidate) {
            if (file_exists_nonempty(candidate, 32)) {
                if (!target.empty()) target.push_back(',');
                target += candidate;
            }
        };
        appendIfExists(lexicons, dir + "/lexicon-us-en.txt");
        // 在 4GB 机型若内存余量 < 650MB 时跳过 12MB 附加英文扩展词典（节省 ~85MB 哈希表堆内存）
        if (!ot_is_low_ram_device() || ot_get_available_memory_bytes() > (650ULL * 1024ULL * 1024ULL)) {
            appendIfExists(lexicons, dir + "/lexicon-en-extra.txt");
        }
        appendIfExists(lexicons, dir + "/lexicon-zh.txt");

        std::string ruleFsts;
        appendIfExists(ruleFsts, dir + "/phone-zh.fst");
        appendIfExists(ruleFsts, dir + "/date-zh.fst");
        appendIfExists(ruleFsts, dir + "/number-zh.fst");

        std::string dictDir = dir + "/dict";
        std::string espeakDir = dir + "/espeak-ng-data";

        SherpaOnnxOfflineTtsConfig ttsCfg;
        std::memset(&ttsCfg, 0, sizeof(ttsCfg));
        ttsCfg.model.kokoro.model = modelPath.c_str();
        ttsCfg.model.kokoro.voices = voicesPath.c_str();
        ttsCfg.model.kokoro.tokens = tokensPath.c_str();
        if (dir_exists(espeakDir)) {
            ttsCfg.model.kokoro.data_dir = espeakDir.c_str();
        }
        configure_kokoro_optional_fields(
            ttsCfg.model.kokoro,
            lexicons.empty() ? "" : lexicons.c_str(),
            dir_exists(dictDir) ? dictDir.c_str() : ""
        );
        ttsCfg.model.num_threads = std::max(2, std::min(4, numThreads));
        ttsCfg.model.debug = 0;
        ttsCfg.model.provider = "cpu";
        if (!ruleFsts.empty()) {
            ttsCfg.rule_fsts = ruleFsts.c_str();
        }
        ttsCfg.max_num_sentences = 1;
        ttsCfg.silence_scale = 0.22f;

        g_kokoro_tts = SherpaOnnxCreateOfflineTts(&ttsCfg);
        if (!g_kokoro_tts) {
            return false;
        }
        g_loaded_kokoro_dir = dir;
    }

    const SherpaOnnxGeneratedAudio * audio = SherpaOnnxOfflineTtsGenerate(
        g_kokoro_tts,
        textUtf8,
        speakerId,
        std::max(0.75f, std::min(1.55f, speed))
    );
    if (!audio || !audio->samples || audio->n <= 0 || audio->sample_rate <= 0) {
        if (audio) SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        return false;
    }

    size_t byteLen = static_cast<size_t>(audio->n) * sizeof(float);
    float * copyBuf = static_cast<float *>(std::malloc(byteLen));
    if (!copyBuf) {
        SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        return false;
    }
    std::memcpy(copyBuf, audio->samples, byteLen);
    outPcm->samples = copyBuf;
    outPcm->sampleCount = audio->n;
    outPcm->sampleRate = audio->sample_rate;
    SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);

    // 4GB 机型若合成后剩余安全内存低于 240MB，主动卸下 Kokoro 大词典回收内存
    if (ot_is_low_ram_device() && ot_get_available_memory_bytes() < (240ULL * 1024ULL * 1024ULL)) {
        release_kokoro_locked();
    }
    return true;
}

extern "C" bool ot_tts_synthesize_supertonic(
    const char * supertonicDir,
    const char * textUtf8,
    const char * langCode,
    int32_t speakerId,
    float speed,
    int32_t numThreads,
    OtGeneratedPcm * outPcm
) {
    if (!outPcm) return false;
    outPcm->samples = nullptr;
    outPcm->sampleCount = 0;
    outPcm->sampleRate = 0;
    if (!supertonicDir || !textUtf8 || textUtf8[0] == '\0') return false;

    std::string dir(supertonicDir);
    std::lock_guard<std::mutex> lock(g_tts_mutex);

    // 4GB iPhone 互斥单驻留策略：加载/运行 Supertonic 外语女声前先卸载占内存更大的 Kokoro
    if (ot_is_low_ram_device() && g_kokoro_tts != nullptr) {
        release_kokoro_locked();
    }

    if (g_supertonic_tts == nullptr || g_loaded_supertonic_dir != dir) {
        release_supertonic_locked();

        if (ot_is_low_ram_device() && ot_get_available_memory_bytes() < (230ULL * 1024ULL * 1024ULL)) {
            return false;
        }

        std::string dp = dir + "/duration_predictor.int8.onnx";
        std::string te = dir + "/text_encoder.int8.onnx";
        std::string ve = dir + "/vector_estimator.int8.onnx";
        std::string vo = dir + "/vocoder.int8.onnx";
        std::string tj = dir + "/tts.json";
        std::string ui = dir + "/unicode_indexer.bin";
        std::string vs = dir + "/voice.bin";

        if (!file_exists_nonempty(dp, 100 * 1024) ||
            !file_exists_nonempty(te, 100 * 1024) ||
            !file_exists_nonempty(ve, 100 * 1024) ||
            !file_exists_nonempty(vo, 100 * 1024) ||
            !file_exists_nonempty(tj, 100) ||
            !file_exists_nonempty(ui, 1024) ||
            !file_exists_nonempty(vs, 1024)) {
            return false;
        }

        SherpaOnnxOfflineTtsConfig ttsCfg;
        std::memset(&ttsCfg, 0, sizeof(ttsCfg));
        ttsCfg.model.supertonic.duration_predictor = dp.c_str();
        ttsCfg.model.supertonic.text_encoder = te.c_str();
        ttsCfg.model.supertonic.vector_estimator = ve.c_str();
        ttsCfg.model.supertonic.vocoder = vo.c_str();
        ttsCfg.model.supertonic.tts_json = tj.c_str();
        ttsCfg.model.supertonic.unicode_indexer = ui.c_str();
        ttsCfg.model.supertonic.voice_style = vs.c_str();
        ttsCfg.model.num_threads = std::max(2, std::min(4, numThreads));
        ttsCfg.model.debug = 0;
        ttsCfg.model.provider = "cpu";
        ttsCfg.max_num_sentences = 1;
        ttsCfg.silence_scale = 0.22f;

        g_supertonic_tts = SherpaOnnxCreateOfflineTts(&ttsCfg);
        if (!g_supertonic_tts) {
            return false;
        }
        g_loaded_supertonic_dir = dir;
    }

    std::string safeLang = (langCode && langCode[0] != '\0') ? std::string(langCode) : "en";
    std::string extraJson = "{\"lang\":\"" + safeLang + "\"}";

    SherpaOnnxGenerationConfig genCfg;
    std::memset(&genCfg, 0, sizeof(genCfg));
    genCfg.silence_scale = 0.20f;
    genCfg.speed = std::max(0.75f, std::min(1.55f, speed));
    genCfg.sid = std::max(0, speakerId);
    genCfg.num_steps = 4;
    genCfg.extra = extraJson.c_str();

    const SherpaOnnxGeneratedAudio * audio = SherpaOnnxOfflineTtsGenerateWithConfig(
        g_supertonic_tts,
        textUtf8,
        &genCfg,
        nullptr,
        nullptr
    );
    if (!audio || !audio->samples || audio->n <= 0 || audio->sample_rate <= 0) {
        if (audio) SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        return false;
    }

    size_t byteLen = static_cast<size_t>(audio->n) * sizeof(float);
    float * copyBuf = static_cast<float *>(std::malloc(byteLen));
    if (!copyBuf) {
        SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
        return false;
    }
    std::memcpy(copyBuf, audio->samples, byteLen);
    outPcm->samples = copyBuf;
    outPcm->sampleCount = audio->n;
    outPcm->sampleRate = audio->sample_rate;
    SherpaOnnxDestroyOfflineTtsGeneratedAudio(audio);
    return true;
}

extern "C" void ot_free_generated_pcm(OtGeneratedPcm * pcm) {
    if (pcm && pcm->samples) {
        std::free(pcm->samples);
        pcm->samples = nullptr;
        pcm->sampleCount = 0;
    }
}

// ==================== 6. 纯 C AudioQueue 16kHz 零异常麦克风采集 ====================

namespace {

constexpr int kNumAqBuffers = 3;
constexpr UInt32 kAqBufferByteSize = 1024; // 512 samples (32ms @ 16000Hz Int16)

std::mutex g_mic_lifecycle_mutex;
std::atomic<bool> g_mic_running{false};
AudioQueueRef g_audio_queue = nullptr;
AudioQueueBufferRef g_audio_buffers[kNumAqBuffers] = {nullptr, nullptr, nullptr};
ot_mic_pcm_cb g_mic_cb = nullptr;
void * g_mic_userdata = nullptr;

void audio_queue_input_callback(
    void * /*inUserData*/,
    AudioQueueRef inAQ,
    AudioQueueBufferRef inBuffer,
    const AudioTimeStamp * /*inStartTime*/,
    UInt32 inNumberPacketDescriptions,
    const AudioStreamPacketDescription * /*inPacketDescs*/
) {
    if (!g_mic_running.load(std::memory_order_acquire)) {
        return;
    }

    if (inBuffer != nullptr && inBuffer->mAudioData != nullptr && inBuffer->mAudioDataByteSize >= 2) {
        int32_t sampleCount = static_cast<int32_t>(inBuffer->mAudioDataByteSize / sizeof(int16_t));
        if (inNumberPacketDescriptions > 0 && static_cast<int32_t>(inNumberPacketDescriptions) < sampleCount) {
            sampleCount = static_cast<int32_t>(inNumberPacketDescriptions);
        }
        const int16_t * pcm16 = static_cast<const int16_t *>(inBuffer->mAudioData);

        float floatBuf[1024];
        std::vector<float> heapBuf;
        float * outFloats = floatBuf;
        if (sampleCount > 1024) {
            heapBuf.resize(static_cast<size_t>(sampleCount));
            outFloats = heapBuf.data();
        }
        for (int32_t i = 0; i < sampleCount; ++i) {
            outFloats[i] = static_cast<float>(pcm16[i]) / 32768.0f;
        }

        ot_mic_pcm_cb cb = g_mic_cb;
        void * ud = g_mic_userdata;
        if (cb != nullptr && g_mic_running.load(std::memory_order_relaxed)) {
            cb(outFloats, sampleCount, ud);
        }
    }

    if (g_mic_running.load(std::memory_order_acquire) && inAQ != nullptr && inBuffer != nullptr) {
        AudioQueueEnqueueBuffer(inAQ, inBuffer, 0, nullptr);
    }
}

void stop_mic_locked() {
    g_mic_running.store(false, std::memory_order_release);
    AudioQueueRef q = g_audio_queue;
    g_audio_queue = nullptr;
    if (q != nullptr) {
        AudioQueueStop(q, true);
        AudioQueueDispose(q, true);
    }
    for (int i = 0; i < kNumAqBuffers; ++i) {
        g_audio_buffers[i] = nullptr;
    }
    g_mic_cb = nullptr;
    g_mic_userdata = nullptr;
}

} // namespace

extern "C" bool ot_mic_start(
    ot_mic_pcm_cb pcmCallback,
    void * userData,
    char * errorBuf,
    size_t errorBufLen
) {
    if (!pcmCallback) {
        set_err(errorBuf, errorBufLen, "无效的麦克风回调指针");
        return false;
    }

    std::lock_guard<std::mutex> lock(g_mic_lifecycle_mutex);
    stop_mic_locked();

    // 使用 Objective-C @try/@catch 保护 AVAudioSession 配置，彻底杜绝任何 NSException 导致进程闪退
    bool sessionOk = false;
    std::string sessionErrStr;
    @try {
        AVAudioSession * session = [AVAudioSession sharedInstance];
        NSError * nsErr = nil;
        [session setCategory:AVAudioSessionCategoryPlayAndRecord
                        mode:AVAudioSessionModeDefault
                     options:(AVAudioSessionCategoryOptionDefaultToSpeaker | AVAudioSessionCategoryOptionAllowBluetooth)
                       error:&nsErr];
        if (nsErr != nil) {
            // 降级兜底：尝试无附加蓝牙参数配置
            nsErr = nil;
            [session setCategory:AVAudioSessionCategoryPlayAndRecord
                     withOptions:AVAudioSessionCategoryOptionDefaultToSpeaker
                           error:&nsErr];
        }
        [session setPreferredIOBufferDuration:0.032 error:nil];
        BOOL activeOk = [session setActive:YES error:&nsErr];
        if (!activeOk && nsErr != nil) {
            sessionErrStr = nsErr.localizedDescription.UTF8String ?: "激活音频会话失败";
        } else {
            sessionOk = true;
        }
    } @catch (NSException * exception) {
        sessionErrStr = exception.reason.UTF8String ?: "音频会话异常";
        sessionOk = false;
    }

    if (!sessionOk) {
        set_err(errorBuf, errorBufLen, sessionErrStr.c_str());
        return false;
    }

    AudioStreamBasicDescription fmt;
    std::memset(&fmt, 0, sizeof(fmt));
    fmt.mSampleRate = 16000.0;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    fmt.mFramesPerPacket = 1;
    fmt.mChannelsPerFrame = 1;
    fmt.mBitsPerChannel = 16;
    fmt.mBytesPerFrame = 2;
    fmt.mBytesPerPacket = 2;

    AudioQueueRef queue = nullptr;
    OSStatus status = AudioQueueNewInput(
        &fmt,
        audio_queue_input_callback,
        nullptr,
        nullptr,
        nullptr,
        0,
        &queue
    );
    if (status != noErr || queue == nullptr) {
        char msg[128];
        std::snprintf(msg, sizeof(msg), "创建 16kHz 硬件录音队列失败 (OSStatus=%d)", static_cast<int>(status));
        set_err(errorBuf, errorBufLen, msg);
        return false;
    }

    for (int i = 0; i < kNumAqBuffers; ++i) {
        status = AudioQueueAllocateBuffer(queue, kAqBufferByteSize, &g_audio_buffers[i]);
        if (status != noErr || g_audio_buffers[i] == nullptr) {
            AudioQueueDispose(queue, true);
            set_err(errorBuf, errorBufLen, "分配音频采集缓冲区失败");
            return false;
        }
        AudioQueueEnqueueBuffer(queue, g_audio_buffers[i], 0, nullptr);
    }

    g_mic_cb = pcmCallback;
    g_mic_userdata = userData;
    g_audio_queue = queue;
    g_mic_running.store(true, std::memory_order_release);

    status = AudioQueueStart(queue, nullptr);
    if (status != noErr) {
        stop_mic_locked();
        char msg[128];
        std::snprintf(msg, sizeof(msg), "启动麦克风录音硬件失败 (OSStatus=%d)", static_cast<int>(status));
        set_err(errorBuf, errorBufLen, msg);
        return false;
    }

    return true;
}

extern "C" void ot_mic_stop(void) {
    std::lock_guard<std::mutex> lock(g_mic_lifecycle_mutex);
    stop_mic_locked();
}

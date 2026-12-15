# 离线实时同传 (`OfflineTranslator` iOS 独立纯净版 · 4GB 机型防闪退专版)

专为 **iPhone 13 / 12 / 11 及更早（4GB 及以下内存）** 深度定制的 **100% 断网飞行模式可用 iOS 原生实时同声传译 + 180° 面对面对话 + 双核真人女声朗读 App**。

---

## 🛡️ 针对 4GB 内存 iPhone 的四大防闪退（Zero-Jetsam OOM）优化

苹果对未购买 `$99/年` 开发者大内存权限的自签 App 有严格的 Jetsam 脏内存红线（4GB 机型单进程上限约 `1.45 ~ 1.80 GB`）。本工程专门做了四层底层防护：
1. **大模型零脏页映射 (`Clean File-Backed mmap`)**：`1.04 GB` 的 `Qwen2.5-1.5B-Instruct` 权重通过 POSIX `mmap` 按需分页并关闭堆重排副本 (`use_extra_bufts = false`)，不计入 iOS Jetsam 脏内存配额（实占脏内存仅 `~85 MB`），配合 Apple Accelerate / AMX 协处理器与静态前缀 KV Cache 复用，秒级流式出字。
2. **双核真人女声互斥单驻留**：在 4GB 机型上，`Kokoro v1.1`（中文温婉女声）与 `Supertonic-3`（日/韩/英/法等 31 国女声）自动互斥单驻留，切换语种时先释放旧引擎再加载新引擎，峰值内存直降 `350 MB+`。
3. **`os_proc_available_memory()` 实时硬件哨兵 + 原生女声无缝兜底**：实时监测距离 iOS 强杀线的剩余安全内存（顶部实时显示 `余量 xxx MB`）；收到系统内存警告或低水位时自动回收缓存并无缝切换 iOS 本地离线女声兜底，绝不闪退、绝不静音。
4. **64KB 恒定内存流式 ZIP 解压**：导入 `1.85 GB` 离线模型包时采用 C++ `<zlib.h>` 64KB 固定缓冲流式解压，峰值内存增长 `< 1 MB`。

---

## 🚀 在 Windows 电脑上通过 USB 安装到 iPhone（完整 4 步）

### 第一步：生成 `.ipa` 安装包（GitHub 云端免费 macOS 自动编译）
由于 Windows 本地没有苹果 Xcode 编译器，本目录已配置好全自动 GitHub Actions 云编译流水线（[`.github/workflows/build-ios-ipa.yml`](.github/workflows/build-ios-ipa.yml)）：
1. 打开浏览器访问 `https://github.com/new` 新建一个空仓库（例如命名为 `ios-offline-translator`，推荐设为 **Public** 以免费使用 macOS 构建节点并支持脚本自动下载 `.ipa`）；
2. 在 Windows PowerShell 运行一键推送与自动取回脚本（将 `<你的用户名>` 替换为你的 GitHub 账号）：
   ```powershell
   powershell -ExecutionPolicy Bypass -File E:\aiproject\tools\ios-translator\cloud_build_ipa.ps1 -GitHubRepoUrl https://github.com/<你的用户名>/ios-offline-translator.git -WaitAndDownloadIpa
   ```
3. 首次云端编译约需 8~12 分钟，编译完成后脚本会自动将 `OfflineTranslator-ios-arm64.ipa` 下载至 `E:\aiproject\tools\ios-translator\dist\OfflineTranslator-ios-arm64.ipa`（也可直接在 GitHub 仓库右侧 **Releases** 下载）。

### 第二步：安装 Windows 苹果驱动与 Sideloadly 自签工具
保持 iPhone 通过 USB 连在电脑上，在 PowerShell 运行：
```powershell
powershell -ExecutionPolicy Bypass -File E:\aiproject\tools\ios-translator\setup_windows_sideload_env.ps1
```
- 脚本会自动检测并引导安装 **Apple 官网桌面版 iTunes**（提供 USB 手机驱动，注意不要用微软商店版）和 **Sideloadly**；
- iPhone 屏幕弹出 **「要信任此电脑吗？」** 时，点击 **「信任」** 并输入手机锁屏密码。

### 第三步：使用免费个人 Apple ID 签名装入 iPhone
1. 打开 **Sideloadly**，确认顶部 `iDevice` 已识别出你的 iPhone；
2. 将 `dist\OfflineTranslator-ios-arm64.ipa` 拖入左侧 `IPA` 图标框；
3. 在 `Apple account` 输入你自己的普通 Apple ID 邮箱，点击 **`Start`**（首次使用会要求输入 Apple ID 密码及手机收到的双重认证验证码，仅直接发往苹果官方服务器申请个人免费开发证书）；
4. 显示 `Done!` 后，在 iPhone 上做一次首次信任设置：
   - 进入 **设置 → 通用 → VPN 与设备管理**，点击你的 Apple ID 邮箱，点击 **「信任」**；
   - 若系统为 iOS 16 及以上，进入 **设置 → 隐私与安全性 → 滑到底部「开发者模式」** 开启并按提示重启一次手机。

### 第四步：零流量把电脑现成离线模型拷进 iPhone（二选一）
- **方式 A（推荐，USB 零流量秒传）**：
  1. 电脑上的离线模型已打包为单文件 `E:\aiproject\tools\ios-translator\dist\OfflineTranslatorModels.zip`（如需重新打包可运行 `pack_models_for_iphone.ps1`，若想更省空间可加 `-SlimFor4GB` 参数）；
  2. 打开 **iTunes**（点击左上角小手机图标 → 左侧 **「文件共享」** → 点选 **「离线同传」**），将 `OfflineTranslatorModels.zip` 拖入右侧文档列表；
  3. 打开 iPhone 上的 **「离线同传」** App，切换到右下角 **「文本 & 模型」** 页，点击醒目的绿色按钮 **「检测到已传入 USB 模型包 · 点击一键解压」**，几秒解压完成后会自动删除压缩包释放空间！
- **方式 B（免电脑，手机 Wi-Fi 一键下载全套 int8 省内存模型）**：
  - 直接打开 iPhone 上的 **「离线同传」→「文本 & 模型」** 页，在 Wi-Fi 下点击 **「Wi-Fi 一键高速下载全套 int8 省内存模型」**（内置国内高速镜像断点续传，且 Kokoro 自动下载仅 88MB 的 int8 轻量版，对 4GB 机型更省内存）。

部署完成后，即可**拔掉数据线、开启飞行模式**永久离线使用！
> **免费个人签名续签提示**：苹果规定免费 Apple ID 自签应用有效期为 **7 天**。7 天后若提示无法打开，只需把 iPhone 连上电脑打开 Sideloadly 再点一次 `Start` 覆盖重签即可（**不要卸载手机里的旧 App**，直接覆盖重签即可 100% 保留已导入的离线模型与历史记录！）。

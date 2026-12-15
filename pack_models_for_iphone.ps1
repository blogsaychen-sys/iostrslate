param(
    [string]$ModelsSourceDir = "E:\aiproject\tools\models",
    [switch]$SlimFor4GB
)

$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$DistDir = Join-Path $ProjectRoot "dist"
New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

$OutZip = Join-Path $DistDir "OfflineTranslatorModels.zip"

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  iPhone 离线同传模型包一键极速打包工具 (零压缩秒解格式)" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

if (-not (Test-Path $ModelsSourceDir)) {
    throw "未找到电脑端离线模型目录: $ModelsSourceDir"
}

# 仅打包移动端所需的四大核心目录（自动跳过桌面端专用的 paraformer-zh 与 punct-ct-transformer，立省 502MB！）
$IncludeFolders = @(
    "denoiser",
    "sense-voice",
    "translation",
    "tts-supertonic"
)
if (-not $SlimFor4GB) {
    $IncludeFolders += "tts-kokoro"
} else {
    Write-Host "[4GB 精简模式] 已跳过桌面端 418MB FP32 Kokoro，中文播报将使用 iOS 原生离线女声（也可在 App 内单独下载 88MB int8 Kokoro）" -ForegroundColor Yellow
}

if (Test-Path $OutZip) {
    Remove-Item -Force $OutZip
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$ZipStream = [System.IO.File]::Open($OutZip, [System.IO.FileMode]::Create, [System.IO.FileAccess]::ReadWrite)
$Archive = New-Object System.IO.Compression.ZipArchive($ZipStream, [System.IO.Compression.ZipArchiveMode]::Create, $false)

$FileCount = 0
$TotalBytes = 0L

try {
    foreach ($folder in $IncludeFolders) {
        $srcFolder = Join-Path $ModelsSourceDir $folder
        if (-not (Test-Path $srcFolder)) {
            Write-Host "[跳过] 未找到目录: $srcFolder" -ForegroundColor DarkYellow
            continue
        }

        Write-Host "正在封装组件: $folder ..." -ForegroundColor Yellow
        $files = Get-ChildItem -Path $srcFolder -Recurse -File
        foreach ($f in $files) {
            $relPath = $f.FullName.Substring($ModelsSourceDir.TrimEnd('\', '/').Length + 1).Replace('\', '/')
            # 采用 NoCompression (Store) 模式：Windows 打包仅需数秒，iPhone 64KB 流式解压零发热秒完成
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $Archive,
                $f.FullName,
                $relPath,
                [System.IO.Compression.CompressionLevel]::NoCompression
            ) | Out-Null
            $FileCount++
            $TotalBytes += $f.Length
        }
    }
} finally {
    $Archive.Dispose()
    $ZipStream.Dispose()
}

$sw.Stop()
$SizeMB = [Math]::Round((Get-Item $OutZip).Length / 1MB, 1)
$Sec = [Math]::Round($sw.Elapsed.TotalSeconds, 1)

Write-Host ""
Write-Host "✅ iPhone 专属离线模型包已生成！" -ForegroundColor Green
Write-Host "📦 文件路径 : $OutZip" -ForegroundColor Green
Write-Host "📊 包含文件 : $FileCount 个文件，总计 $SizeMB MB (耗时 ${Sec}s)" -ForegroundColor Green
Write-Host "👉 导入方法 : 将此单个 ZIP 文件拖入 iTunes / Apple Devices / 爱思助手的「文件共享 -> 离线同传」，在手机 App 内点击绿色按钮即可一键解压！" -ForegroundColor Cyan

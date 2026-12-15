param(
    [Parameter(Mandatory = $false)]
    [string]$GitHubRepoUrl = "",
    [switch]$WaitAndDownloadIpa
)

$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ProjectRoot

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  iOS 离线同传 App · GitHub 云端 macOS 自动编译同步工具" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

if ([string]::IsNullOrWhiteSpace($GitHubRepoUrl)) {
    Write-Host "用法说明：" -ForegroundColor Yellow
    Write-Host "  1. 在浏览器打开 https://github.com/new 新建一个空仓库（例如命名为 ios-offline-translator，建议选 Public 以便免费使用云端 macOS 编译并自动取回 IPA）"
    Write-Host "  2. 执行以下命令自动推送并触发云端打包："
    Write-Host "     powershell -ExecutionPolicy Bypass -File E:\aiproject\tools\ios-translator\cloud_build_ipa.ps1 -GitHubRepoUrl https://github.com/<你的用户名>/ios-offline-translator.git -WaitAndDownloadIpa" -ForegroundColor Green
    exit 0
}

if (-not (Test-Path (Join-Path $ProjectRoot ".git"))) {
    git init
}

git branch -M main
git add -A

$status = git status --porcelain
if (-not [string]::IsNullOrWhiteSpace($status)) {
    git commit -m "Build OfflineTranslator iOS arm64 (4GB RAM optimized)"
}

$existingRemote = git remote
if ($existingRemote -contains "origin") {
    git remote set-url origin $GitHubRepoUrl
} else {
    git remote add origin $GitHubRepoUrl
}

Write-Host "🚀 正在推送 iOS 源码至 GitHub 触发云端 macOS Xcode 自动打包..." -ForegroundColor Yellow
git push -u origin main --force
if ($LASTEXITCODE -ne 0) {
    throw "Git 推送失败，请确认仓库地址正确并在弹出的 GitHub 登录窗口完成授权。"
}

$CleanWebUrl = $GitHubRepoUrl -replace '\.git$', ''
$ActionsUrl = "$CleanWebUrl/actions"
$ReleaseIpaUrl = "$CleanWebUrl/releases/download/ios-latest/OfflineTranslator-ios-arm64.ipa"

Write-Host ""
Write-Host "✅ 已成功触发 GitHub Actions 云端 macOS 编译！" -ForegroundColor Green
Write-Host "🔗 实时编译进度页 : $ActionsUrl" -ForegroundColor Cyan
Start-Process $ActionsUrl

if ($WaitAndDownloadIpa) {
    $DistDir = Join-Path $ProjectRoot "dist"
    New-Item -ItemType Directory -Force -Path $DistDir | Out-Null
    $OutIpa = Join-Path $DistDir "OfflineTranslator-ios-arm64.ipa"

    Write-Host ""
    Write-Host "⏳ 正在等待云端 macOS 编译完成并自动下载 IPA（首次编译约需 8~12 分钟，后续有缓存仅需 1 分钟）..." -ForegroundColor Yellow
    $StartWait = Get-Date
    for ($i = 1; $i -le 60; $i++) {
        Start-Sleep -Seconds 25
        $ElapsedMin = [Math]::Round(((Get-Date) - $StartWait).TotalMinutes, 1)
        try {
            $resp = Invoke-WebRequest -Uri $ReleaseIpaUrl -Method Head -UseBasicParsing -ErrorAction Stop
            if ($resp.StatusCode -eq 200) {
                Write-Host "🎉 检测到云端 IPA 已发布！正在自动下载至本地 dist 目录..." -ForegroundColor Green
                Invoke-WebRequest -Uri $ReleaseIpaUrl -OutFile $OutIpa -UseBasicParsing
                $SizeMB = [Math]::Round((Get-Item $OutIpa).Length / 1MB, 2)
                Write-Host "✅ 下载完成: $OutIpa ($SizeMB MB)" -ForegroundColor Green
                exit 0
            }
        } catch {
            Write-Host "  [等待中 ${ElapsedMin} 分钟] 云端正在编译 C++ 推理框架与 Swift 应用..." -ForegroundColor DarkGray
        }
    }
    Write-Host "⚠️ 自动轮询超时（若是 Private 私有仓库需在浏览器进入 $ActionsUrl 手动点击 Artifacts 下载 OfflineTranslator-ios-arm64-ipa）。" -ForegroundColor Yellow
}

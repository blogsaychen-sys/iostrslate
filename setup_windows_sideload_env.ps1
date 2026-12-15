$ErrorActionPreference = "Stop"

$ProjectRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$DownloadDir = Join-Path $ProjectRoot "dist\installers"
New-Item -ItemType Directory -Force -Path $DownloadDir | Out-Null

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  Windows -> iPhone USB 自签环境检测与一键安装辅助工具" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan

$HasAppleDriver = (Test-Path "C:\Program Files\Common Files\Apple\Mobile Device Support") -or
                  (Test-Path "C:\Program Files\iTunes\iTunes.exe")
$SideloadlyExe = Join-Path $env:LOCALAPPDATA "Sideloadly\sideloadly.exe"
$HasSideloadly = Test-Path $SideloadlyExe

Write-Host "[检测 1] Apple USB 驱动 (官网非商店版 iTunes) : $(if ($HasAppleDriver) { '✅ 已安装' } else { '❌ 未安装' })"
Write-Host "[检测 2] Sideloadly 免费 Apple ID 自签工具   : $(if ($HasSideloadly) { '✅ 已安装' } else { '❌ 未安装' })"
Write-Host ""

if (-not $HasAppleDriver) {
    $ItunesInstaller = Join-Path $DownloadDir "iTunes64Setup.exe"
    if (-not (Test-Path $ItunesInstaller)) {
        Write-Host "正在从 Apple 官方下载 Windows 64位桌面版 iTunes (提供 USB 手机通信驱动)..." -ForegroundColor Yellow
        Invoke-WebRequest -Uri "https://www.apple.com/itunes/download/win64" -OutFile $ItunesInstaller -UseBasicParsing
    }
    Write-Host "👉 正在启动 iTunes 安装向导（装完后在 iPhone 屏幕弹出「要信任此电脑吗？」时点击「信任」并输入锁屏密码）：" -ForegroundColor Cyan
    Start-Process -FilePath $ItunesInstaller -Wait
}

if (-not $HasSideloadly) {
    $SideloadlyInstaller = Join-Path $DownloadDir "SideloadlySetup64.exe"
    if (-not (Test-Path $SideloadlyInstaller)) {
        Write-Host "正在从 Sideloadly 官方下载 Windows 64位自签工具..." -ForegroundColor Yellow
        Invoke-WebRequest -Uri "https://sideloadly.io/SideloadlySetup64.exe" -OutFile $SideloadlyInstaller -UseBasicParsing
    }
    Write-Host "👉 正在启动 Sideloadly 安装向导：" -ForegroundColor Cyan
    Start-Process -FilePath $SideloadlyInstaller -Wait
}

$IpaPath = Join-Path $ProjectRoot "dist\OfflineTranslator-ios-arm64.ipa"
if (Test-Path $SideloadlyExe) {
    if (Test-Path $IpaPath) {
        Write-Host "✅ 检测到已编译好的 IPA，正在打开 Sideloadly 并载入安装包..." -ForegroundColor Green
        Start-Process -FilePath $SideloadlyExe -ArgumentList "`"$IpaPath`""
    } else {
        Write-Host "✅ Sideloadly 已就绪！待获取 dist\OfflineTranslator-ios-arm64.ipa 后拖入即可一键签名安装到 iPhone。" -ForegroundColor Green
        Start-Process -FilePath $SideloadlyExe
    }
}

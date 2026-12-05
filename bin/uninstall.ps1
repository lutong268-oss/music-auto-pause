# uninstall.ps1 -- 停止守护进程并取消开机自启
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$root = Split-Path -Parent $PSScriptRoot
$main = Join-Path $root 'MusicAutoPause.ps1'
$pidFile = Join-Path $root 'state\daemon.pid'

# ---- 1. 停进程（先按 pid 文件，再按命令行兜底）----
$stopped = 0
if (Test-Path -LiteralPath $pidFile) {
    $old = (Get-Content -LiteralPath $pidFile -Raw).Trim()
    if ($old) {
        $p = Get-Process -Id ([int]$old) -ErrorAction SilentlyContinue
        if ($p) { Stop-Process -Id $p.Id -Force; $stopped++; Write-Host "已停止 pid=$old" -ForegroundColor Green }
    }
    Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
}
foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue)) {
    if ($p.CommandLine -and $p.CommandLine.IndexOf($main, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue; $stopped++
        Write-Host "已停止残留进程 pid=$($p.ProcessId)" -ForegroundColor Green
    }
}
if ($stopped -eq 0) { Write-Host '没有正在运行的守护进程' -ForegroundColor DarkGray }

# ---- 2. 取消自启 ----
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'MusicAutoPause.lnk'
if (Test-Path -LiteralPath $lnk) {
    Remove-Item -LiteralPath $lnk -Force
    Write-Host "已删除启动项: $lnk" -ForegroundColor Green
}
$oldEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$null = & schtasks.exe /Query /TN 'MusicAutoPause' 2>$null
if ($LASTEXITCODE -eq 0) {
    $null = & schtasks.exe /Delete /TN 'MusicAutoPause' /F 2>$null
    Write-Host '已删除计划任务 MusicAutoPause' -ForegroundColor Green
}
$ErrorActionPreference = $oldEap

# ---- 3. 确保没有遗留静音（只处理音乐类 App，不动别的进程）----
$cfgPath = Join-Path $root 'config.json'
$musicApps = @()
if (Test-Path -LiteralPath $cfgPath) {
    try {
        $json = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        if ($json.musicApps) { $musicApps = @($json.musicApps) }
    } catch { }
}
. (Join-Path $root 'lib\_wasapi.ps1')
foreach ($a in @(Get-WasapiSession | Where-Object { $_.Muted -and $_.ProcessId -gt 0 })) {
    $isMusic = $false
    foreach ($m in $musicApps) { if ($a.ProcessName -and $a.ProcessName.IndexOf([string]$m, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $isMusic = $true } }
    if (-not $isMusic) { continue }
    $n = Set-ProcessMute -ProcessId $a.ProcessId -SessionId $null -Mute $false
    if ($n -gt 0) { Write-Host "已解除静音: $($a.ProcessName)" -ForegroundColor Yellow }
}
Write-Host '卸载完成' -ForegroundColor Green

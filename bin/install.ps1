# install.ps1 -- 注册开机自启并立即启动守护进程
# 用法（任选其一）：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\install.ps1 -Mode Task     # 计划任务方式（可能弹 UAC）
param(
    [ValidateSet('Startup', 'Task')][string]$Mode = 'Startup',
    [switch]$NoStart
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8

$root = Split-Path -Parent $PSScriptRoot
$main = Join-Path $root 'MusicAutoPause.ps1'
$psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $main)) { throw "找不到主程序: $main" }

# ---- 1. 无窗口启动器（仓库自带，按自身位置定位；缺了才重建）----
$vbs = Join-Path $root 'run-hidden.vbs'
if (-not (Test-Path -LiteralPath $vbs)) {
    $lines = @(
        "' MusicAutoPause launcher - no console window. Portable: resolves its own folder.",
        'Set fso = CreateObject("Scripting.FileSystemObject")',
        'Set sh = CreateObject("WScript.Shell")',
        'scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)',
        'ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"',
        'cmd = """" & ps & """ -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & scriptDir & "\MusicAutoPause.ps1"""',
        'sh.Run cmd, 0, False'
    )
    [System.IO.File]::WriteAllLines($vbs, $lines, [System.Text.Encoding]::Default)
    Write-Host "启动器已生成: $vbs" -ForegroundColor DarkGray
}

# ---- 2. 注册自启 ----
if ($Mode -eq 'Startup') {
    $startup = [Environment]::GetFolderPath('Startup')
    $lnkPath = Join-Path $startup 'MusicAutoPause.lnk'
    $ws = New-Object -ComObject WScript.Shell
    $lnk = $ws.CreateShortcut($lnkPath)
    $lnk.TargetPath = Join-Path $env:SystemRoot 'System32\wscript.exe'
    $lnk.Arguments = '"' + $vbs + '"'
    $lnk.WorkingDirectory = $root
    $lnk.WindowStyle = 7
    $lnk.Description = '视频开始时自动暂停音乐'
    $lnk.Save()
    Write-Host "已注册开机自启（启动文件夹）: $lnkPath" -ForegroundColor Green
} else {
    $tr = '"' + $psExe + '" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $main + '"'
    $oldEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $r = & schtasks.exe /Create /TN 'MusicAutoPause' /SC ONLOGON /RL LIMITED /F /TR $tr 2>$null
    $code = $LASTEXITCODE
    $ErrorActionPreference = $oldEap
    if ($code -ne 0) {
        Write-Host "计划任务创建失败（通常需要管理员权限）：$r" -ForegroundColor Yellow
        Write-Host '可改用默认的 -Mode Startup（启动文件夹，不需要管理员）。' -ForegroundColor Yellow
    } else {
        Write-Host '已注册开机自启（计划任务 MusicAutoPause）' -ForegroundColor Green
    }
}

# ---- 3. 立即启动（已在跑就不重复启动）----
if (-not $NoStart) {
    $pidFile = Join-Path $root 'state\daemon.pid'
    $running = $false
    if (Test-Path -LiteralPath $pidFile) {
        $old = (Get-Content -LiteralPath $pidFile -Raw).Trim()
        if ($old -and (Get-Process -Id ([int]$old) -ErrorAction SilentlyContinue)) { $running = $true }
    }
    if ($running) {
        Write-Host "守护进程已在运行 (pid $old)，跳过启动" -ForegroundColor DarkGray
    } else {
        & wscript.exe $vbs
        Start-Sleep -Seconds 3
        if (Test-Path -LiteralPath $pidFile) {
            Write-Host ("守护进程已启动 (pid {0})" -f (Get-Content -LiteralPath $pidFile -Raw).Trim()) -ForegroundColor Green
        } else {
            Write-Host '守护进程似乎没起来，请手动运行 run-hidden.vbs 并查看 logs 目录' -ForegroundColor Yellow
        }
    }
}

Write-Host ''
Write-Host '自检命令：' -ForegroundColor Cyan
Write-Host "  $psExe -NoProfile -ExecutionPolicy Bypass -File `"$main`" -Status"
Write-Host "  $psExe -NoProfile -ExecutionPolicy Bypass -File `"$main`" -List"
Write-Host "  $psExe -NoProfile -ExecutionPolicy Bypass -File `"$main`" -TestPauseSec 3"

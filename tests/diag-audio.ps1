# diag-audio.ps1 -- 诊断：假播放器到底有没有产生音频会话
param([int]$Wait = 2)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $root 'lib\_wasapi.ps1')

$play = Join-Path $root 'tmp\play.ps1'
Write-Host "启动: powershell.exe -File $play" -ForegroundColor Cyan
$p = Start-Process powershell.exe -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$play`"") -PassThru -WindowStyle Hidden
Start-Sleep -Seconds $Wait

Write-Host ("子进程存活: {0}" -f [bool](Get-Process -Id $p.Id -ErrorAction SilentlyContinue)) -ForegroundColor Cyan
Get-WasapiSession | Sort-Object Peak -Descending |
    Select-Object ProcessId, ProcessName, State, @{ n = 'Peak'; e = { '{0:F4}' -f $_.Peak } }, Muted |
    Format-Table -AutoSize

Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue

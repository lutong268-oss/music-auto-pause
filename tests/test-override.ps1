# test-override.ps1 -- 回归测试：视频期间用户手动恢复播放，工具应当让路（不升级静音、不强行再暂停）
param([int]$VideoSec = 10, [int]$ResumeAfterSec = 4)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'lib\_smtc.ps1')

$sim = Join-Path $root 'tests\simulate-video.ps1'
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sim -Seconds $VideoSec
Start-Sleep -Seconds $ResumeAfterSec

$music = @(Get-SmtcSession -SkipProperties | Where-Object { $_.AppId -like '*QQMusic*' -or $_.AppId -like '*cloudmusic*' }) | Select-Object -First 1
if (-not $music) { Write-Host '没有找到音乐会话，测试跳过' -ForegroundColor Yellow; exit 1 }
$ok = Invoke-SmtcCommand -Session $music.Raw -Action Play
Write-Host ("模拟用户按播放: {0}" -f $ok) -ForegroundColor Yellow

Start-Sleep -Seconds ($VideoSec - $ResumeAfterSec + 8)
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $sim -Stop
Write-Host '测试结束，看日志判定' -ForegroundColor Cyan

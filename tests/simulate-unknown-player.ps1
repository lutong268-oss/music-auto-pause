# simulate-unknown-player.ps1 -- 验证"没登记过的播放器"也能被识别
# 手法：把 powershell.exe 复制成一个陌生名字（zzplayer.exe），
#   命令行尾巴挂一个假视频路径（跟双击本地视频时的进程长得一样），
#   播放 0.5Hz 亚音频（人耳听不见、WASAPI 峰值表读得到）。
param([int]$Seconds = 8, [switch]$Stop)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot
$tmp = Join-Path $root 'tmp'
if (-not (Test-Path -LiteralPath $tmp)) { New-Item -ItemType Directory -Path $tmp -Force | Out-Null }

if ($Stop) {
    Get-Process -Name 'zzplayer' -ErrorAction SilentlyContinue | Stop-Process -Force
    Write-Host '未知播放器已停止' -ForegroundColor Yellow
    return
}

$wav = Join-Path $tmp 'tone-0.5hz.wav'
if (-not (Test-Path -LiteralPath $wav)) { throw "缺少测试音频，先跑一次 simulate-video.ps1 生成 $wav" }

$player = Join-Path $tmp 'zzplayer.exe'
if (-not (Test-Path -LiteralPath $player)) {
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Destination $player -Force
}

$play = Join-Path $tmp 'play-zz.ps1'
$body = @"
`$p = New-Object Media.SoundPlayer '$wav'
`$p.Load()
[System.IO.File]::WriteAllText('$(Join-Path $tmp 'zz-start.txt')', (Get-Date).ToString('HH:mm:ss.fff'))
`$p.PlayLooping()
Start-Sleep -Seconds $Seconds
`$p.Stop()
"@
[System.IO.File]::WriteAllText($play, $body, (New-Object System.Text.UTF8Encoding($true)))

Get-Process -Name 'zzplayer' -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 200

# 关键：命令行里带一个 .mp4 路径，模拟"双击本地视频打开播放器"
$fakeVideo = 'C:\Users\Public\Videos\movie.mp4'
$proc = Start-Process -FilePath $player -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$play`"", "`"$fakeVideo`"") -PassThru -WindowStyle Hidden
Write-Host ("陌生播放器已启动: zzplayer.exe pid={0}，命令行含 {1}，持续 {2} 秒" -f $proc.Id, $fakeVideo, $Seconds) -ForegroundColor Yellow

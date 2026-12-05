# simulate-video.ps1 -- 端到端测试用的"假视频源"
# 思路：把 powershell.exe 复制成 vlc.exe，让它循环播放一段 0.5Hz 的亚音频。
#   人耳听不见（频率远低于听觉下限），但 WASAPI 峰值表读得到 → 监控端会判定"有视频在放"。
# 这样就能在不打开真实视频、不打扰你的前提下，验证 检测→暂停→恢复 整条链路。
param(
    [int]$Seconds = 15,
    [switch]$Stop
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tmp = Join-Path $root 'tmp'
if (-not (Test-Path -LiteralPath $tmp)) { New-Item -ItemType Directory -Path $tmp -Force | Out-Null }

if ($Stop) {
    Get-Process -Name 'vlc' -ErrorAction SilentlyContinue | Stop-Process -Force
    Write-Host '假视频源已停止' -ForegroundColor Yellow
    return
}

$wav = Join-Path $tmp 'tone-0.5hz.wav'
if (-not (Test-Path -LiteralPath $wav)) {
    $rate = 44100; $secs = 10; $amp = 0.20; $freq = 0.5
    $count = $rate * $secs
    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    $dataBytes = $count * 2
    $bw.Write([char[]]'RIFF'); $bw.Write([int](36 + $dataBytes))
    $bw.Write([char[]]'WAVE'); $bw.Write([char[]]'fmt ')
    $bw.Write([int]16); $bw.Write([int16]1); $bw.Write([int16]1)
    $bw.Write([int]$rate); $bw.Write([int]($rate * 2)); $bw.Write([int16]2); $bw.Write([int16]16)
    $bw.Write([char[]]'data'); $bw.Write([int]$dataBytes)
    for ($i = 0; $i -lt $count; $i++) {
        $v = [int16][Math]::Round($amp * 32767 * [Math]::Sin(2 * [Math]::PI * $freq * ($i / $rate)))
        $bw.Write($v)
    }
    $bw.Flush(); [System.IO.File]::WriteAllBytes($wav, $ms.ToArray()); $bw.Close()
    Write-Host "已生成亚音频测试文件: $wav" -ForegroundColor DarkGray
}

$player = Join-Path $tmp 'vlc.exe'
if (-not (Test-Path -LiteralPath $player)) {
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Destination $player -Force
    Write-Host "已准备假播放器进程: $player" -ForegroundColor DarkGray
}

# 播放脚本单独落盘：绕开 Start-Process 参数拼接里的引号地狱
$play = Join-Path $tmp 'play.ps1'
$stamp = Join-Path $tmp 'player-start.txt'
$body = @"
`$p = New-Object Media.SoundPlayer '$wav'
`$p.Load()
[System.IO.File]::WriteAllText('$stamp', (Get-Date).ToString('HH:mm:ss.fff'))
`$p.PlayLooping()
Start-Sleep -Seconds $Seconds
`$p.Stop()
"@
[System.IO.File]::WriteAllText($play, $body, (New-Object System.Text.UTF8Encoding($true)))

Get-Process -Name 'vlc' -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 200

$proc = Start-Process -FilePath $player -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$play`"") -PassThru -WindowStyle Hidden
Write-Host ("假视频源已启动: vlc.exe pid={0}，持续 {1} 秒" -f $proc.Id, $Seconds) -ForegroundColor Yellow

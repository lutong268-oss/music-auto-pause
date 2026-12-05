# fix-stuck-music.ps1 -- 兜底恢复：把被本工具静音/暂停的音乐放回来
# 用途：如果哪天数据异常导致音乐被静音后没恢复，跑一下这条就回到正常播放。
param([string]$Match = 'QQMusic|cloudmusic|Spotify|foobar2000')
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $root 'lib\_wasapi.ps1')
$n = 0
foreach ($a in @(Get-WasapiSession)) {
    if (-not $a.Muted) { continue }
    if ($a.ProcessName -notmatch $Match) { continue }
    $n += Set-ProcessMute -ProcessId $a.ProcessId -SessionId $null -Mute $false
}
Write-Host ("已解除静音的会话数: {0}" -f $n) -ForegroundColor Green

. (Join-Path $root 'lib\_smtc.ps1')
$s = @(Get-SmtcSession -SkipProperties | Where-Object { $_.AppId -match $Match }) | Select-Object -First 1
if ($s) {
    if ($s.Status -eq 'Playing') {
        Write-Host ("{0} 已经在播放" -f $s.AppId) -ForegroundColor DarkGray
    } else {
        $ok = Invoke-SmtcCommand -Session $s.Raw -Action Play
        Write-Host ("恢复播放: {0} → {1}" -f $s.AppId, $ok) -ForegroundColor Green
    }
} else {
    Write-Host '没有找到音乐会话，可能播放器没开' -ForegroundColor Yellow
}

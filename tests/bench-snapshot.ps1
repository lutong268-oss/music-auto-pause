# bench-snapshot.ps1 -- 量一轮检测的真实耗时，拆开看钱花在哪
param([int]$N = 20)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $root 'MusicAutoPause.ps1')   # 只加载函数

function Measure-Op([string]$Name, [scriptblock]$Block) {
    $null = & $Block                      # 预热一次
    $sw = [Diagnostics.Stopwatch]::StartNew()
    for ($i = 0; $i -lt $N; $i++) { $null = & $Block }
    $sw.Stop()
    $ms = $sw.Elapsed.TotalMilliseconds / $N
    Write-Host ("{0,-28} {1,7:N1} ms/次" -f $Name, $ms)
    return $ms
}

$wasapi = Measure-Op 'WASAPI 会话枚举' { Get-WasapiSession }
$smtcSkip = Measure-Op 'SMTC 会话(不取曲名)' { Get-SmtcSession -SkipProperties }
$smtcFull = Measure-Op 'SMTC 会话(取曲名/歌手)' { Get-SmtcSession }
$snap = Measure-Op '完整一轮 Snapshot' { Get-Snapshot }

""
foreach ($p in @(150, 300, 600)) {
    "轮询 {0,3} ms/次 → 单核占用约 {1,5:N1}%" -f $p, ($snap / $p * 100)
}
"说明：以上是纯检测成本；PowerShell 宿主本身常驻约 110MB 内存不随轮询变化。"

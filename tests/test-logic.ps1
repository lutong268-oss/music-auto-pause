# test-logic.ps1 -- 判定逻辑单测（不碰真实播放，纯数据驱动）
# 用法：powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\test-logic.ps1
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$root = Split-Path -Parent $PSScriptRoot

. (Join-Path $root 'MusicAutoPause.ps1')   # 只会加载函数（脚本内有 dot-source 保护）

$script:pass = 0
$script:fail = 0

function Assert-True([bool]$Cond, [string]$Name) {
    if ($Cond) { $script:pass++; Write-Host ("  [PASS] {0}" -f $Name) -ForegroundColor Green }
    else { $script:fail++; Write-Host ("  [FAIL] {0}" -f $Name) -ForegroundColor Red }
}

function New-FakeSmtc([string]$appId, [string]$status, [string]$title = '') {
    [pscustomobject]@{ AppId = $appId; Status = $status; PlaybackType = 'Music'; Title = $title; Artist = ''; Raw = $null }
}
function New-FakeAudio([string]$name, [int]$ProcId, [double]$peak, [bool]$muted = $false, [bool]$sys = $false) {
    [pscustomobject]@{
        ProcessId = $ProcId; ProcessName = $name; DisplayName = $name
        SessionIdentifier = "fake|$name|$ProcId"; Peak = [float]$peak; Muted = $muted
        State = 1; IsSystemSounds = $sys
    }
}
function New-FakeSnap($smtc, $audio) {
    [pscustomobject]@{ Smtc = @($smtc); Audio = @($audio); At = Get-Date }
}

function Copy-Cfg($c) { $n = [ordered]@{}; foreach ($k in $c.Keys) { $n[$k] = $c[$k] }; $n }

$Cfg = $script:Cfg

Write-Host '--- 1. 名字匹配 ---' -ForegroundColor Cyan
Assert-True (Test-NameInList 'QQMusic.exe' $Cfg.musicApps) 'QQMusic.exe 命中 musicApps'
Assert-True (Test-NameInList 'cloudmusic.exe' $Cfg.musicApps) 'cloudmusic.exe 命中 musicApps'
Assert-True (-not (Test-NameInList 'msedge' $Cfg.musicApps)) 'msedge 不算音乐'
Assert-True (Test-SameApp 'QQMusic.exe' 'QQMusic') 'QQMusic.exe ↔ QQMusic 同应用'
Assert-True (Test-SameApp 'Spotify.exe' 'Spotify') 'Spotify.exe ↔ Spotify 同应用'
Assert-True (-not (Test-SameApp 'MSEdge' 'QQMusic')) '不同应用不误判'

Write-Host '--- 2. 浏览器视频 + 音乐 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @(
    (New-FakeSmtc 'MSEdge' 'Playing' '某番剧 第3集'),
    (New-FakeSmtc 'QQMusic.exe' 'Playing' '踩.脚.踏.车')
) @(
    (New-FakeAudio 'msedge' 100 0.30),
    (New-FakeAudio 'QQMusic' 200 0.12)
)
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
$mt = Get-MusicTargets -Snapshot $snap -Cfg $Cfg
Assert-True (@($hits | Where-Object { $_.Kind -eq 'smtc' -and $_.Name -eq 'MSEdge' }).Count -eq 1) '浏览器 Playing 被认定为视频'
Assert-True (@($hits | Where-Object { $_.Name -eq 'QQMusic' }).Count -eq 0) '音乐自身不算视频'
Assert-True $mt.IsPlaying '识别到音乐正在播放'
Assert-True (@($mt.Smtc | Where-Object { $_.AppId -eq 'QQMusic.exe' }).Count -eq 1) '音乐 SMTC 会话就位'

Write-Host '--- 3. 只有音乐，没有视频 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @((New-FakeSmtc 'QQMusic.exe' 'Playing' 'A')) @((New-FakeAudio 'QQMusic' 200 0.12))
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
Assert-True ($hits.Count -eq 0) '只有音乐时不产生视频判定'

Write-Host '--- 4. 微信语音 / 系统声音不误伤 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @() @(
    (New-FakeAudio 'WeChatAppEx' 300 0.40),
    (New-FakeAudio 'SystemSounds' 400 0.50 $false $true)
)
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
Assert-True ($hits.Count -eq 0) '微信/系统声音被忽略'

Write-Host '--- 5. 无 SMTC 的播放器：靠音频持续时长 ---' -ForegroundColor Cyan
$hitSince = @{}
$snap = New-FakeSnap @() @((New-FakeAudio 'PotPlayerMini64' 500 0.25))
$hits1 = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince $hitSince)
Assert-True ($hits1.Count -eq 1 -and $hits1[0].Sustained -eq $false) '刚出声：先记时，不立刻判定'
$hitSince['PotPlayerMini64'] = (Get-Date).AddSeconds(-5)
$hits2 = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince $hitSince)
Assert-True ($hits2.Count -eq 1 -and $hits2[0].Sustained -eq $true) '持续出声：判定为视频'

Write-Host '--- 5b. 游戏/其它程序的音效不算视频（hybrid）---' -ForegroundColor Cyan
$hitSince = @{ 'SomeGame' = (Get-Date).AddSeconds(-5) }
$snap = New-FakeSnap @() @((New-FakeAudio 'SomeGame' 600 0.35))
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince $hitSince)
Assert-True ($hits.Count -eq 0) 'hybrid 下未登记的进程出声不暂停音乐'
$cfgAudio = Copy-Cfg $Cfg; $cfgAudio.mode = 'audio'
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $cfgAudio -HitSince $hitSince)
Assert-True ($hits.Count -eq 1) 'audio 模式下则全按视频处理（用户显式选择）'

Write-Host '--- 6. 静音播放的网课（Playing 但没声音）---' -ForegroundColor Cyan
$snap = New-FakeSnap @((New-FakeSmtc 'chrome.exe' 'Playing' '课程学习_智慧树')) @(
    (New-FakeAudio 'chrome' 100 0.000),
    (New-FakeAudio 'QQMusic' 200 0.12)
)
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
Assert-True ($hits.Count -eq 0) '静音网课不触发暂停（当前报告的 bug）'
Assert-True (Get-MusicTargets -Snapshot $snap -Cfg $Cfg).IsPlaying '同时音乐仍在播放，应当照常放歌'
$cfgLoose = Copy-Cfg $Cfg; $cfgLoose.requireAudioForVideo = $false
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $cfgLoose -HitSince @{})
Assert-True (@($hits | Where-Object { $_.Sustained }).Count -ge 1) '关掉 requireAudioForVideo 后恢复旧行为'

Write-Host '--- 6b. 有声视频 + 静音网课同时存在 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @(
    (New-FakeSmtc 'chrome.exe' 'Playing' '课程学习_智慧树'),
    (New-FakeSmtc 'MSEdge' 'Playing' '某番剧')
) @(
    (New-FakeAudio 'chrome' 100 0.000),
    (New-FakeAudio 'msedge' 101 0.25),
    (New-FakeAudio 'QQMusic' 200 0.10)
)
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
$s = @($hits | Where-Object { $_.Sustained }); Assert-True ($s.Count -eq 1 -and $s[0].Name -eq 'MSEdge') '只认有声的那个，静音网课被跳过'

Write-Host '--- 6c. 本地视频：认文件不认软件 ---' -ForegroundColor Cyan
Assert-True (Test-VideoSource -ProcessId 1 -ProcessName 'quark' -Cfg $Cfg -CommandLine '') '名单内的夸克直接算'
Assert-True (Test-VideoSource -ProcessId 1 -ProcessName 'SomeUnknownApp' -Cfg $Cfg -CommandLine '"C:\Users\x\Desktop\movie.mkv" --single-argument "C:\Users\x\Desktop\movie.mkv"') '没登记的播放器：命令行带 .mkv 算视频'
Assert-True (Test-VideoSource -ProcessId 1 -ProcessName 'SomeUnknownApp' -Cfg $Cfg -CommandLine '' -Title 'MusicAutoPause-中文宣传片.mp4 - 播放器') '没登记的播放器：窗口标题带 .mp4 算视频'
Assert-True (-not (Test-VideoSource -ProcessId 1 -ProcessName 'SomeGame' -Cfg $Cfg -CommandLine '"C:\Games\game.exe"' -Title 'Genshin Impact')) '游戏不算视频'

Write-Host '--- 6d. UWP 播放器：AppId 对不上进程名时的兜底 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @((New-FakeSmtc 'Microsoft.ZuneVideo_8wekyb3d8bbwe!Microsoft.ZuneVideo' 'Playing' '电影和电视')) @(
    (New-FakeAudio 'Video.UI' 700 0.30)
)
Assert-True (Test-AppAudible -Snapshot $snap -AppId 'Microsoft.ZuneVideo_8wekyb3d8bbwe!Microsoft.ZuneVideo' -Cfg $Cfg) '全場只有一个非音乐进程在出声 → 认定有声'
$snap = New-FakeSnap @((New-FakeSmtc 'chrome.exe' 'Playing' '课程')) @(
    (New-FakeAudio 'chrome' 100 0.000),
    (New-FakeAudio 'QQMusic' 200 0.12)
)
Assert-True (-not (Test-AppAudible -Snapshot $snap -AppId 'chrome.exe' -Cfg $Cfg)) '静音网课 + 只有音乐在响 → 仍判无声'
Write-Host '--- 7. 已暂停的会话不触发 ---' -ForegroundColor Cyan
$snap = New-FakeSnap @((New-FakeSmtc 'MSEdge' 'Paused' '暂停中')) @((New-FakeAudio 'msedge' 100 0.000))
$hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince @{})
Assert-True ($hits.Count -eq 0) '暂停状态的会话不触发'

Write-Host '--- 8. strict / whitelist 模式 ---' -ForegroundColor Cyan
$cfgStrict = Copy-Cfg $Cfg; $cfgStrict.mode = 'strict'
$snap = New-FakeSnap @() @((New-FakeAudio 'PotPlayerMini64' 500 0.25))
$hitSince = @{ 'PotPlayerMini64' = (Get-Date).AddSeconds(-5) }
Assert-True (@(Get-VideoHits -Snapshot $snap -Cfg $cfgStrict -HitSince $hitSince).Count -eq 0) 'strict 模式忽略纯音频路径'

$cfgWhite = Copy-Cfg $Cfg; $cfgWhite.mode = 'whitelist'
$snap = New-FakeSnap @((New-FakeSmtc 'UnKnownApp' 'Playing' 'x')) @()
Assert-True (@(Get-VideoHits -Snapshot $snap -Cfg $cfgWhite -HitSince @{ 'UnKnownApp' = (Get-Date).AddSeconds(-5) }).Count -eq 0) 'whitelist 模式忽略未登记应用'

Write-Host ''
Write-Host ("结果：{0} 通过 / {1} 失败" -f $script:pass, $script:fail) -ForegroundColor $(if ($script:fail -eq 0) { 'Green' } else { 'Red' })
if ($script:fail -gt 0) { exit 1 }

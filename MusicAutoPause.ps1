<#
.SYNOPSIS
    MusicAutoPause —— 视频一出声，音乐自动暂停；视频结束，音乐自动续播。

.DESCRIPTION
    检测层（"媒体播放源"从哪来）：
      1. SMTC 全局媒体控制：系统里每个注册了媒体会话的播放源（浏览器、播放器、音乐 App）
         都会出现在这里，带 播放/暂停 状态和曲目名，并且可以直接下发暂停指令。
      2. WASAPI 音频会话：默认输出设备上"谁在真的出声"，按进程给出实时峰值/静音状态。
    处置层（怎么让音乐停下来）分三档，逐级降级：
      1. SMTC TryPauseAsync  —— 真正的暂停，音乐 App 自己按暂停键，恢复后从原位置续播；
      2. WM_APPCOMMAND 媒体键 —— 播放器不响应 SMTC 时，直接给它主窗口发"暂停"命令；
      3. 音频会话静音         —— 兜底，只静音这个 App 的音频会话，其它声音不受影响。

.PARAMETER List
    打印当前检测到的播放源与判定结果，不改动任何东西。排查"为啥没生效"先看它。

.PARAMETER Once
    只跑一轮判定（配合 -DryRun 就是纯观察）。

.PARAMETER DryRun
    只记录"本来要做什么"，不真的暂停/静音。

.PARAMETER TestPauseSec
    自检：找到正在播放的音乐，暂停 N 秒后恢复，用来验证暂停通道是否通。

.PARAMETER Status
    查看后台守护进程是否在跑。

.PARAMETER DurationSec
    只运行 N 秒后退出（默认常驻）。

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -List
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -TestPauseSec 3
#>
[CmdletBinding()]
param(
    [string]$ConfigPath = '',
    [switch]$List,
    [switch]$Once,
    [switch]$DryRun,
    [int]$TestPauseSec = 0,
    [switch]$Status,
    [int]$DurationSec = 0,
    [string]$LogLevel = ''
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [Text.Encoding]::UTF8 } catch { }

$script:Root = $PSScriptRoot
if (-not $script:Root) { $script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $ConfigPath) { $ConfigPath = Join-Path $script:Root 'config.json' }

. (Join-Path $script:Root 'lib\_smtc.ps1')
. (Join-Path $PSScriptRoot 'lib\_wasapi.ps1')

# ---------------------------------------------------------------- 配置

function Get-DefaultConfig {
    [ordered]@{
        # strict = 只看 SMTC 的播放状态（最准，几乎零误报）
        # audio  = 只看"非音乐进程是否持续出声"（覆盖没有媒体键的播放器）
        # hybrid = 两者任一命中（默认）
        # whitelist = 只有 videoApps 里的应用才算视频
        mode             = 'hybrid'

        musicApps        = @('QQMusic', 'cloudmusic', 'Netease', 'Spotify', 'foobar2000',
                             'kugou', 'KuGou', 'iTunes', 'AIMP', 'Music.UI', 'AppleMusic',
                             '虾米', '千千', '酷狗', '酷我', '网易云')
        videoApps        = @('msedge', 'chrome', 'firefox', 'brave', 'opera', 'vivaldi', 'quark',
                             'vlc', 'PotPlayer', 'PotPlayerMini', 'mpc-hc', 'mpc-hc64', 'mpc-be', 'mpv',
                             'bilibili', 'iqiyi', 'qyclient', 'TencentVideo', 'QQLive', 'Youku', 'Plex',
                             'KMPlayer', 'GOM', 'mplayer', 'wmplayer', 'Video.UI', 'Microsoft.Photos',
                             'ZuneVideo', 'Xmp', 'QQPlayer', 'Storm', 'Kodi')
        ignoreApps       = @('SystemSounds', 'Weixin', 'WeChatAppEx', 'WeChat', 'explorer',
                             'wallpaper64', 'SearchApp', 'ShellExperienceHost', 'pwsh',
                             'powershell', 'conhost', 'WindowsTerminal', 'OpenConsole',
                             'ScreenClippingHost', 'DeepSeek Harness', 'MusicAutoPause')

        pollMs           = 150       # 快档：只查 SMTC，负责"浏览器视频一开始就发现"
        audioPollMs      = 300       # 慢档：多久真扫一次 WASAPI 音频会话（带进程名缓存后 ~4ms）
        triggerDelayMs   = 300       # 视频持续这么久才动手（防止误触）
        videoSustainMs   = 1000      # 纯音频路径下，非音乐进程要持续出声这么久才算视频
        resumeDelaySec   = 4         # 视频停止多久后恢复音乐
        resumeMusic      = $true     # 视频结束后是否自动续播音乐
        pauseMethod      = 'auto'    # auto | smtc | appcmd | mute
        appCommandMode   = 'pause'   # pause(发"暂停") | toggle(发"播放/暂停")
        audioPeakThreshold = 0.002   # 峰值阈值，低于它视为没出声
        requireAudioForVideo = $true # 必须真的有声才算视频（排除静音网课/静音标签页）
        localVideoRegex  = '\.(mp4|mkv|avi|mov|wmv|flv|f4v|ts|m2ts|m4v|webm|rmvb|rm|mpg|mpeg|3gp|ogv|asf|vob)\b'
        logLevel         = 'info'    # debug | info | warn | error
        console          = $true     # 前台运行时打印状态
    }
}

$script:Cfg = Get-DefaultConfig
if (Test-Path -LiteralPath $ConfigPath) {
    try {
        $json = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        foreach ($p in $json.PSObject.Properties) { $script:Cfg[$p.Name] = $p.Value }
    } catch {
        Write-Host "[warn] config.json 解析失败，改用默认配置: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}
if ($LogLevel) { $script:Cfg.logLevel = $LogLevel }

$script:LogDir = Join-Path $script:Root 'logs'
$script:StateDir = Join-Path $script:Root 'state'
$script:AudioCache = @()
$script:ProcDetailCache = @{}
$script:AudioCacheAt = [datetime]::MinValue
foreach ($d in @($script:LogDir, $script:StateDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}
$script:LogPath = Join-Path $script:LogDir ('music-autopause-{0}.log' -f (Get-Date -Format 'yyyyMMdd'))
$script:PidPath = Join-Path $script:StateDir 'daemon.pid'

# ---------------------------------------------------------------- 日志

function Write-AppLog {
    param(
        [Parameter(Mandatory)][string]$Message,
        [ValidateSet('debug', 'info', 'warn', 'error')][string]$Level = 'info'
    )
    $rank = @{ debug = 0; info = 1; warn = 2; error = 3 }
    if ($rank[$Level] -lt $rank[[string]$script:Cfg.logLevel]) { return }

    $line = '[{0}] {1,-5} {2}' -f (Get-Date -Format 'HH:mm:ss.fff'), $Level.ToUpper(), $Message
    if ($script:Cfg.console) {
        $color = switch ($Level) { 'warn' { 'Yellow' } 'error' { 'Red' } 'debug' { 'DarkGray' } default { 'Gray' } }
        Write-Host $line -ForegroundColor $color
    }
    try {
        Add-Content -LiteralPath $script:LogPath -Encoding UTF8 -Value ('{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd'), $line)
    } catch { }
}

# ---------------------------------------------------------------- 判定逻辑（纯函数，便于单测）

function Test-NameInList {
    param([string]$Name, $List)
    if ([string]::IsNullOrWhiteSpace($Name) -or $null -eq $List) { return $false }
    foreach ($p in $List) {
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        if ($Name.IndexOf([string]$p, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    }
    return $false
}

function Test-SameApp {
    <#  SMTC 的 AppId 与进程名是否指同一个应用。
        例：'QQMusic.exe' ↔ 'QQMusic'、'Microsoft.ZuneMusic_8wekyb3d8bbwe!Microsoft.ZuneMusic' ↔ 'Music.UI'  #>
    param([string]$AppId, [string]$ProcessName)
    if ([string]::IsNullOrWhiteSpace($AppId) -or [string]::IsNullOrWhiteSpace($ProcessName)) { return $false }
    $a = $AppId -replace '\.exe$', ''
    $a = ($a -split '!')[0]
    $a = $a -replace '_[a-z0-9]{13}$', ''
    if ($a.Equals($ProcessName, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    if ($a.IndexOf($ProcessName, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    if ($ProcessName.IndexOf($a, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $true }
    return $false
}

function Get-Snapshot {
    <#  双档轮询：
        -Fast  只查 SMTC（1ms），音频会话沿用缓存；到 audioPollMs 才真扫一次（~42ms）
        不带 -Fast 时强制全量刷新（-List / -Once / 处置动作用）  #>
    param([switch]$Fast)

    $smtc = @()
    try { $smtc = @(Get-SmtcSession) } catch { Write-AppLog "读取 SMTC 失败: $($_.Exception.Message)" -Level debug }

    $now = Get-Date
    $age = ($now - $script:AudioCacheAt).TotalMilliseconds
    if ((-not $Fast) -or $age -ge [double]$script:Cfg.audioPollMs) {
        try {
            $script:AudioCache = @(Get-WasapiSession)
            $script:AudioCacheAt = $now
        } catch { Write-AppLog "读取音频会话失败: $($_.Exception.Message)" -Level debug }
    }

    [pscustomobject]@{ Smtc = $smtc; Audio = $script:AudioCache; At = $now }
}

function Get-MusicTargets {
    <#  谁算"音乐"：SMTC 里处于 Playing 的音乐应用 + 音频层真的在出声的音乐进程  #>
    param($Snapshot, $Cfg)
    $smtcMusic = @($Snapshot.Smtc | Where-Object {
            $_.Status -eq 'Playing' -and (Test-NameInList $_.AppId $Cfg.musicApps)
        })
    $audioMusic = @($Snapshot.Audio | Where-Object {
            (-not $_.IsSystemSounds) -and $_.ProcessId -gt 0 -and (-not $_.Muted) -and
            $_.Peak -ge $Cfg.audioPeakThreshold -and (Test-NameInList $_.ProcessName $Cfg.musicApps)
        })
    [pscustomobject]@{
        Smtc      = $smtcMusic
        Audio     = $audioMusic
        IsPlaying = (($smtcMusic.Count + $audioMusic.Count) -gt 0)
    }
}

function Get-ProcessDetail {
    <#  取进程的命令行和主窗口标题，带 20 秒缓存（Get-CimInstance 单次要几十毫秒）  #>
    param([int]$ProcessId)
    if (-not $script:ProcDetailCache) { $script:ProcDetailCache = @{} }
    $hit = $script:ProcDetailCache[$ProcessId]
    if ($hit -and ((Get-Date) - $hit.At).TotalSeconds -lt 20) { return $hit }

    $cmd = ''; $title = ''
    try { $cmd = [string](Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction Stop).CommandLine } catch { }
    try { $title = [string](Get-Process -Id $ProcessId -ErrorAction Stop).MainWindowTitle } catch { }
    $info = [pscustomobject]@{ CommandLine = $cmd; Title = $title; At = Get-Date }
    $script:ProcDetailCache[$ProcessId] = $info
    if ($script:ProcDetailCache.Count -gt 200) { $script:ProcDetailCache.Clear(); $script:ProcDetailCache[$ProcessId] = $info }
    return $info
}

function Test-VideoSource {
    <#  这个进程算不算"在放视频"。三级证据，认文件不认软件：
        1) 在 videoApps 名单里（快，最常见）
        2) 命令行里带着视频文件路径（双击文件打开 → 播放器进程带路径）
        3) 窗口标题里带着视频文件名（文件对话框/拖拽打开、单实例复用的情况）
        这样夸克、电影和电视、任何没登记过的播放器都能覆盖。  #>
    param([int]$ProcessId, [string]$ProcessName, $Cfg, [string]$CommandLine, [string]$Title)

    if (Test-NameInList $ProcessName $Cfg.videoApps) { return $true }

    $re = $Cfg['localVideoRegex']
    if (-not $re) { $re = '\.(mp4|mkv|avi|mov|wmv|flv|f4v|ts|m2ts|m4v|webm|rmvb|rm|mpg|mpeg|3gp|ogv|asf|vob)\b' }

    if (-not $PSBoundParameters.ContainsKey('CommandLine')) {
        $d = Get-ProcessDetail -ProcessId $ProcessId
        $CommandLine = $d.CommandLine
        $Title = $d.Title
    }
    if ($CommandLine -and ($CommandLine -match $re)) { return $true }
    if ($Title -and ($Title -match $re)) { return $true }
    return $false
}

function Test-AppAudible {
    <#  这个应用此刻是不是真的在出声（有会话、没被静音、峰值够大）。
        用来排除"静音的网课/静音标签页"：它们照样报 Playing，但不该按掉音乐。
        兜底：AppId 与进程名对不上时（UWP、套壳浏览器常见），只要全场只有一个非音乐进程在出声，
        就认定是它。  #>
    param($Snapshot, [string]$AppId, $Cfg)
    $count = 0
    foreach ($a in $Snapshot.Audio) {
        if ($a.IsSystemSounds -or $a.ProcessId -le 0) { continue }
        if ($a.Muted) { continue }
        if ($a.Peak -lt $Cfg.audioPeakThreshold) { continue }
        if (Test-NameInList $a.ProcessName $Cfg.musicApps) { continue }
        if (Test-NameInList $a.ProcessName $Cfg.ignoreApps) { continue }
        if (Test-SameApp $AppId $a.ProcessName) { return $true }
        $count++
    }
    # 兜底只在"同时只有一个非音乐媒体会话"时启用，否则无法归属，宁可不判
    if ($count -eq 1) {
        $others = @($Snapshot.Smtc | Where-Object {
                $_.Status -eq 'Playing' -and
                -not (Test-NameInList $_.AppId $Cfg.musicApps) -and
                -not (Test-NameInList $_.AppId $Cfg.ignoreApps)
            })
        if ($others.Count -le 1) { return $true }
    }
    return $false
}

function Get-VideoHits {
    <#  谁算"视频"：非音乐、非忽略的播放源正在播放/正在出声
        返回每条命中；Sustained=$false 表示刚出声、还没到持续阈值  #>
    param($Snapshot, $Cfg, [hashtable]$HitSince)

    $hits = @()
    $now = Get-Date
    $requireAudio = $true
    if ($null -ne $Cfg['requireAudioForVideo']) { $requireAudio = [bool]$Cfg['requireAudioForVideo'] }

    if ($Cfg.mode -ne 'audio') {
        foreach ($s in $Snapshot.Smtc) {
            if ($s.Status -ne 'Playing') { continue }
            if (Test-NameInList $s.AppId $Cfg.musicApps) { continue }
            if (Test-NameInList $s.AppId $Cfg.ignoreApps) { continue }
            if ($Cfg.mode -eq 'whitelist' -and -not (Test-NameInList $s.AppId $Cfg.videoApps)) { continue }
            # 关键：静音播放的页面/客户端仍报 Playing，必须有"真的在出声"的证据才算视频
            if ($requireAudio -and -not (Test-AppAudible -Snapshot $Snapshot -AppId $s.AppId -Cfg $Cfg)) { continue }
            $hits += [pscustomobject]@{
                Kind = 'smtc'; Name = $s.AppId; Detail = $s.Title; Sustained = $true
            }
        }
    }

    if ($Cfg.mode -ne 'strict') {
        # hybrid 的音频路径只认 videoApps 里登记的播放器：
        # 游戏、语音、其它程序的音效即便在出声，也不会把音乐按掉。
        $needVideoList = ($Cfg.mode -eq 'hybrid' -or $Cfg.mode -eq 'whitelist')
        $seen = @{}
        foreach ($a in $Snapshot.Audio) {
            if ($a.IsSystemSounds -or $a.ProcessId -le 0) { continue }
            if ($a.Muted) { continue }
            if ($a.Peak -lt $Cfg.audioPeakThreshold) { continue }
            if (Test-NameInList $a.ProcessName $Cfg.musicApps) { continue }
            if (Test-NameInList $a.ProcessName $Cfg.ignoreApps) { continue }
            # hybrid/whitelist 下：不在名单里，但命令行或窗口标题带着视频文件 → 也算视频
            if ($needVideoList -and -not (Test-VideoSource -ProcessId $a.ProcessId -ProcessName $a.ProcessName -Cfg $Cfg)) { continue }

            $key = [string]$a.ProcessName
            $seen[$key] = $true
            if (-not $HitSince.ContainsKey($key)) { $HitSince[$key] = $now }
            $dur = ($now - $HitSince[$key]).TotalMilliseconds
            $hits += [pscustomobject]@{
                Kind      = 'audio'
                Name      = $key
                Detail    = ('peak={0:F3}' -f $a.Peak)
                Sustained = ($dur -ge $Cfg.videoSustainMs)
            }
        }
        foreach ($k in @($HitSince.Keys)) { if (-not $seen.ContainsKey($k)) { $HitSince.Remove($k) } }
    }
    $hits
}

function Get-MusicProcess {
    param($Cfg)
    $found = @()
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        if (Test-NameInList $p.ProcessName $Cfg.musicApps) { $found += $p }
    }
    $found
}

# ---------------------------------------------------------------- 动作

function Invoke-PauseMusic {
    <#  按 pauseMethod 逐级尝试暂停音乐，返回"恢复时需要反做"的动作清单。
        设计为严格降级：上一档成功就不再往下一档做，避免既暂停又静音。  #>
    param($Snapshot, $Cfg, [switch]$DryRun)

    $actions = @()
    $targets = Get-MusicTargets -Snapshot $Snapshot -Cfg $Cfg

    # 档位 1：SMTC 真暂停（最干净，恢复后从原位续播）
    if ($Cfg.pauseMethod -in @('auto', 'smtc') -and $targets.Smtc.Count -gt 0) {
        foreach ($s in $targets.Smtc) {
            if ($DryRun) {
                Write-AppLog "[dry-run] 会通过 SMTC 暂停: $($s.AppId)《$($s.Title)》" -Level warn
                $actions += @{ kind = 'smtc'; app = $s.AppId; title = $s.Title }
                continue
            }
            if (Invoke-SmtcCommand -Session $s.Raw -Action Pause) {
                Write-AppLog "已暂停音乐（SMTC）: $($s.AppId)《$($s.Title)》"
                $actions += @{ kind = 'smtc'; app = $s.AppId; title = $s.Title }
            } else {
                Write-AppLog "SMTC 暂停被拒绝: $($s.AppId)，转用媒体键" -Level warn
            }
        }
    }

    # 档位 2：WM_APPCOMMAND 媒体键（只发给音乐进程自己的窗口，不会误伤别的播放器）
    $pausedApps = @($actions | Where-Object { $_.kind -eq 'smtc' } | ForEach-Object { [string]$_.app })
    if ($Cfg.pauseMethod -in @('auto', 'appcmd')) {
        $cmd = 47   # APPCOMMAND_MEDIA_PAUSE
        if ($Cfg.appCommandMode -eq 'toggle') { $cmd = 14 }
        foreach ($p in @(Get-MusicProcess -Cfg $Cfg)) {
            if ($p.MainWindowHandle -eq 0) { continue }
            $done = $false
            foreach ($app in $pausedApps) { if (Test-SameApp $app $p.ProcessName) { $done = $true } }
            if ($done) { continue }
            if ($DryRun) {
                Write-AppLog "[dry-run] 会发媒体键暂停: $($p.ProcessName) (pid $($p.Id))" -Level warn
                $actions += @{ kind = 'appcmd'; pid = $p.Id; name = $p.ProcessName }
                continue
            }
            if ([Wasapi]::SendMediaCommand($p.Id, $cmd)) {
                Write-AppLog "已发媒体键暂停: $($p.ProcessName) (pid $($p.Id))"
                $actions += @{ kind = 'appcmd'; pid = $p.Id; name = $p.ProcessName }
            }
        }
    }

    # 档位 3：等一会儿复核，确实还在出声才静音该 App 的音频会话
    if ($Cfg.pauseMethod -in @('auto', 'mute')) {
        if ($DryRun) {
            $snap2 = $Snapshot
        } else {
            Start-Sleep -Milliseconds 700
            $snap2 = Get-Snapshot
        }
        foreach ($a in (Get-MusicTargets -Snapshot $snap2 -Cfg $Cfg).Audio) {
            # 该进程若有 SMTC 会话且已经不在 Playing，说明暂停已生效，不必再静音
            $stillPlaying = $false
            foreach ($s in $snap2.Smtc) {
                if ((Test-SameApp $s.AppId $a.ProcessName) -and $s.Status -eq 'Playing') { $stillPlaying = $true }
            }
            if (-not $stillPlaying -and $pausedApps.Count -gt 0) {
                $mine = $false
                foreach ($app in $pausedApps) { if (Test-SameApp $app $a.ProcessName) { $mine = $true } }
                if ($mine) { continue }
            }
            if ($DryRun) {
                Write-AppLog "[dry-run] 会静音音乐会话: $($a.ProcessName)" -Level warn
                $actions += @{ kind = 'mute'; pid = $a.ProcessId; name = $a.ProcessName; sessions = @($a.SessionIdentifier) }
                continue
            }
            $n = Set-ProcessMute -ProcessId $a.ProcessId -SessionId $null -Mute $true
            if ($n -le 0) { continue }
            Write-AppLog "已静音音乐会话: $($a.ProcessName) (pid $($a.ProcessId))" -Level warn
            $actions += @{ kind = 'mute'; pid = $a.ProcessId; name = $a.ProcessName; sessions = @($a.SessionIdentifier) }
        }
    }

    $actions
}

function Invoke-ResumeMusic {
    param([object[]]$Actions, $Cfg)
    foreach ($act in $Actions) {
        switch ($act.kind) {
            'smtc' {
                $sess = @(Get-SmtcSession -SkipProperties | Where-Object { $_.AppId -eq $act.app }) | Select-Object -First 1
                if ($sess -and (Invoke-SmtcCommand -Session $sess.Raw -Action Play)) {
                    Write-AppLog "已续播音乐（SMTC）: $($act.app)"
                } else {
                    Write-AppLog "续播失败: $($act.app)" -Level warn
                }
            }
            'appcmd' {
                $cmd = 46  # APPCOMMAND_MEDIA_PLAY
                if ([Wasapi]::SendMediaCommand([int]$act.pid, $cmd)) { Write-AppLog "已续播音乐（媒体键）: $($act.name)" }
            }
            'mute' {
                $n = Set-ProcessMute -ProcessId ([int]$act.pid) -SessionId $null -Mute $false
                if ($n -gt 0) { Write-AppLog "已解除静音: $($act.name)" }
            }
        }
    }
}

# ---------------------------------------------------------------- 展示

function Show-PlaybackList {
    param($Snapshot, $Cfg)

    Write-Host ''
    Write-Host '=== SMTC 媒体会话（系统注册的播放源） ===' -ForegroundColor Cyan
    if ($Snapshot.Smtc.Count -eq 0) {
        Write-Host '  (没有)' -ForegroundColor DarkGray
    } else {
        $Snapshot.Smtc | Select-Object -Property @(
            @{ n = 'AppId'; e = { $_.AppId } },
            @{ n = '状态'; e = { $_.Status } },
            @{ n = '判定'; e = {
                    if (Test-NameInList $_.AppId $Cfg.musicApps) { '音乐' }
                    elseif (Test-NameInList $_.AppId $Cfg.ignoreApps) { '忽略' }
                    elseif ($_.Status -eq 'Playing' -and $Cfg['requireAudioForVideo'] -ne $false -and
                            -not (Test-AppAudible -Snapshot $Snapshot -AppId $_.AppId -Cfg $Cfg)) { '无声·不暂停音乐' }
                    elseif (Test-NameInList $_.AppId $Cfg.videoApps) { '视频' }
                    else { '其它' }
                }
            },
            @{ n = '内容'; e = { if ($_.Title) { $_.Title } else { $_.PlaybackType } } }
        ) | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
    }

    Write-Host '=== 音频会话（实际出声的进程） ===' -ForegroundColor Cyan
    $Snapshot.Audio | Select-Object -Property @(
        @{ n = 'PID'; e = { $_.ProcessId } },
        @{ n = '进程'; e = { if ($_.ProcessName) { $_.ProcessName } else { '(系统)' } } },
        @{ n = '状态'; e = { switch ($_.State) { 1 { 'Active' } 0 { 'Idle' } default { "St=$($_.State)" } } } },
        @{ n = '峰值'; e = { '{0:F3}' -f $_.Peak } },
        @{ n = '静音'; e = { if ($_.Muted) { 'Y' } else { '' } } },
        @{ n = '判定'; e = {
                if ($_.IsSystemSounds) { '系统声音' }
                elseif (Test-NameInList $_.ProcessName $Cfg.musicApps) { '音乐' }
                elseif (Test-NameInList $_.ProcessName $Cfg.ignoreApps) { '忽略' }
                else { '其它' }
            }
        }
    ) | Format-Table -AutoSize | Out-String -Width 200 | Write-Host

    $hits = @(Get-VideoHits -Snapshot $Snapshot -Cfg $Cfg -HitSince @{})
    $sustained = @($hits | Where-Object { $_.Sustained })
    Write-Host ("=== 结论 ===  生效模式: {0}" -f $Cfg.mode) -ForegroundColor Cyan
    if ($sustained.Count -gt 0) {
        Write-Host ('  当前判定为「正在放视频」: ' + (($sustained | ForEach-Object { "$($_.Name)($($_.Kind))" }) -join ', ')) -ForegroundColor Yellow
    } else {
        Write-Host '  当前判定为「没有视频」，音乐不会被干预' -ForegroundColor DarkGray
    }
    $mt = Get-MusicTargets -Snapshot $Snapshot -Cfg $Cfg
    if ($mt.IsPlaying) {
        $who = @(@($mt.Smtc | ForEach-Object { $_.AppId }) + @($mt.Audio | ForEach-Object { $_.ProcessName }) | Select-Object -Unique)
        Write-Host ('  正在播放的音乐: ' + [string]::Join(', ', $who)) -ForegroundColor Green
    } else {
        Write-Host '  当前没有检测到正在播放的音乐' -ForegroundColor DarkGray
    }
    Write-Host ''
}

# ---------------------------------------------------------------- 自检

function Invoke-SelfTest {
    param([int]$Seconds, $Cfg)

    $snap = Get-Snapshot
    $mt = Get-MusicTargets -Snapshot $snap -Cfg $Cfg
    if (-not $mt.IsPlaying) {
        Write-Host '当前没有在播放的音乐，自检跳过。请先放一首歌再运行 -TestPauseSec。' -ForegroundColor Yellow
        $names = @(Get-MusicProcess -Cfg $Cfg | ForEach-Object { $_.ProcessName } | Select-Object -Unique)
        if ($names.Count -gt 0) {
            Write-Host ("（已识别到的音乐进程: {0}）" -f [string]::Join(', ', $names)) -ForegroundColor DarkGray
        }
        return
    }
    $who = @(@($mt.Smtc | ForEach-Object { $_.AppId }) + @($mt.Audio | ForEach-Object { $_.ProcessName }) | Select-Object -Unique)
    Write-AppLog ("自检开始，音乐: {0}" -f [string]::Join(', ', $who)) 'info'
    $acts = @(Invoke-PauseMusic -Snapshot $snap -Cfg $Cfg)
    if ($acts.Count -eq 0) { Write-AppLog '自检：没有任何暂停通道生效' -Level error; return }
    Start-Sleep -Seconds ([Math]::Max(1, $Seconds))
    $snap2 = Get-Snapshot
    $still = Get-MusicTargets -Snapshot $snap2 -Cfg $Cfg
    $detail = @()
    foreach ($s in $snap2.Smtc) { if (Test-NameInList $s.AppId $Cfg.musicApps) { $detail += "$($s.AppId)=$($s.Status)" } }
    foreach ($a in $snap2.Audio) {
        if (Test-NameInList $a.ProcessName $Cfg.musicApps) { $detail += ('{0}:peak={1:F3},muted={2}' -f $a.ProcessName, $a.Peak, $a.Muted) }
    }
    Write-AppLog ("自检：暂停后仍在播放={0} [{1}]" -f $still.IsPlaying, [string]::Join('; ', $detail)) 'info'
    Invoke-ResumeMusic -Actions $acts -Cfg $Cfg
    Write-AppLog '自检结束' 'info'
}

# ---------------------------------------------------------------- 主循环

function Test-AlreadyRunning {
    <#  单实例保护：pid 文件里的进程还活着、且命令行确实是本脚本，才算"已有实例"  #>
    if (-not (Test-Path -LiteralPath $script:PidPath)) { return $null }
    $old = ''
    try { $old = (Get-Content -LiteralPath $script:PidPath -Raw -ErrorAction Stop).Trim() } catch { return $null }
    $oldId = 0
    if (-not [int]::TryParse($old, [ref]$oldId)) { return $null }
    if (-not (Get-Process -Id $oldId -ErrorAction SilentlyContinue)) { return $null }
    try {
        $ci = Get-CimInstance Win32_Process -Filter "ProcessId=$oldId" -ErrorAction Stop
        if ($ci -and $ci.CommandLine -and $ci.CommandLine.IndexOf('MusicAutoPause.ps1', [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $oldId }
    } catch { }
    return $null
}

function Start-Monitor {
    param($Cfg, [switch]$DryRun, [int]$DurationSec)

    $running = Test-AlreadyRunning
    if ($running) {
        Write-AppLog ("已有实例在运行 (pid {0})，本次启动直接退出" -f $running) 'info'
        return
    }

    $actions = @()          # 我们做过的、需要反做的动作
    $hitSince = @{}         # 纯音频路径的"首次出声"时间
    $videoSince = $null     # 视频首次出现的时刻
    $videoClearSince = $null
    $lastActionAt = [datetime]::MinValue
    $checkAt = $null        # 暂停后复核时间点（没停住就升级）
    $userOverride = $false  # 用户手动把音乐放回来了
    $pauseVerified = $false # 暂停是否已复核确认真停住
    $startedAt = Get-Date

    $PID | Out-File -LiteralPath $script:PidPath -Encoding ascii
    Write-AppLog ("守护启动 pid={0} 模式={1} 快档={2}ms 慢档={3}ms 续播延迟={4}s" -f $PID, $Cfg.mode, $Cfg.pollMs, $Cfg.audioPollMs, $Cfg.resumeDelaySec)

    try {
        while ($true) {
            try {
                $now = Get-Date
                if ($DurationSec -gt 0 -and ($now - $startedAt).TotalSeconds -ge $DurationSec) { break }

                # 平时按慢档扫音频省 CPU；一旦在跟踪候选 / 已有视频 / 动过音乐，就每轮都扫
                $watchAudio = ($hitSince.Count -gt 0) -or ($actions.Count -gt 0) -or ($null -ne $videoSince)
                $snap = Get-Snapshot -Fast:(-not $watchAudio)
                $hits = @(Get-VideoHits -Snapshot $snap -Cfg $Cfg -HitSince $hitSince)
                $videoRaw = (@($hits | Where-Object { $_.Sustained }).Count -gt 0)

                # --- 视频出现/消失计时 ---
                if ($videoRaw) {
                    if (-not $videoSince) {
                        $videoSince = $now
                        Write-AppLog ("检测到视频源: {0}" -f (($hits | Where-Object { $_.Sustained } | ForEach-Object { "$($_.Name)($($_.Kind))" }) -join ',')) 'debug'
                    }
                    $videoClearSince = $null
                } else {
                    $videoSince = $null
                    if ($actions.Count -gt 0 -and -not $videoClearSince) { $videoClearSince = $now }
                }

                $videoActive = ($videoSince -and ($now - $videoSince).TotalMilliseconds -ge $Cfg.triggerDelayMs)

                $mt = Get-MusicTargets -Snapshot $snap -Cfg $Cfg

                # --- 视频 + 音乐同时在响 → 暂停 ---
                if ($videoActive -and -not $DryRun) {
                    if ($actions.Count -eq 0 -and -not $userOverride) {
                        if ($mt.IsPlaying) {
                            $actions = @(Invoke-PauseMusic -Snapshot $snap -Cfg $Cfg)
                            $lastActionAt = $now
                            $checkAt = $now.AddMilliseconds(1500)   # 1.5 秒后复核：真停住了没有
                            $pauseVerified = $false
                        }
                    } elseif ($actions.Count -gt 0) {
                        if (-not $pauseVerified -and $checkAt -and $now -ge $checkAt) {
                            # 复核：还听得见（峰值）才算暂停失败，SMTC 的 Playing 状态会滞后，不能拿它当判据
                            if ($mt.Audio.Count -gt 0) {
                                $extra = @()
                                foreach ($a in $mt.Audio) {
                                    if (Set-ProcessMute -ProcessId $a.ProcessId -SessionId $null -Mute $true) {
                                        $extra += @{ kind = 'mute'; pid = $a.ProcessId; name = $a.ProcessName; sessions = @($a.SessionIdentifier) }
                                    }
                                }
                                if ($extra.Count -gt 0) {
                                    $actions += $extra
                                    $lastActionAt = $now
                                    Write-AppLog '暂停未生效（仍在出声），已升级为静音音乐会话' 'warn'
                                }
                            }
                            $pauseVerified = $true
                            $checkAt = $null
                        } elseif ($pauseVerified -and $mt.Audio.Count -gt 0 -and ($now - $lastActionAt).TotalSeconds -gt 2) {
                            # 我们停住之后又真的响起来 = 用户自己接着听，本次视频内让路
                            Write-AppLog '音乐被手动恢复播放，本次视频期间不再干预' 'warn'
                            $userOverride = $true
                            $actions = @()
                        }
                    }
                } elseif ($videoActive -and $DryRun -and $mt.IsPlaying -and $actions.Count -eq 0) {
                    $actions = @(Invoke-PauseMusic -Snapshot $snap -Cfg $Cfg -DryRun)
                    $lastActionAt = $now
                }

                # --- 视频结束 → 恢复 ---
                if (-not $videoRaw -and $actions.Count -gt 0 -and $videoClearSince -and -not $DryRun) {
                    if (($now - $videoClearSince).TotalSeconds -ge $Cfg.resumeDelaySec) {
                        if ($Cfg.resumeMusic) { Invoke-ResumeMusic -Actions $actions -Cfg $Cfg }
                        $actions = @()
                        $userOverride = $false
                        $checkAt = $null
                        $pauseVerified = $false
                    }
                }
                if (-not $videoRaw -and $DryRun -and $actions.Count -gt 0 -and $videoClearSince -and ($now - $videoClearSince).TotalSeconds -ge $Cfg.resumeDelaySec) {
                    Write-AppLog '[dry-run] 视频结束，会恢复音乐' 'warn'
                    $actions = @()
                }

                Start-Sleep -Milliseconds ([int]$Cfg.pollMs)
            } catch {
                # 单轮出错（设备切换、会话失效、WinRT 抽风）不能让守护整体挂掉
                Write-AppLog ("循环内异常，2 秒后继续: {0}" -f $_.Exception.Message) 'error'
                Start-Sleep -Seconds 2
            }
        }
    } finally {
        # 退出时如果音乐还被我们按着，先放回来，避免"人走了音乐还停着"
        if ($actions.Count -gt 0 -and -not $DryRun) {
            try { Invoke-ResumeMusic -Actions $actions -Cfg $Cfg } catch { }
        }
        if (Test-Path -LiteralPath $script:PidPath) { Remove-Item -LiteralPath $script:PidPath -Force -ErrorAction SilentlyContinue }
        Write-AppLog '守护退出'
    }
}

# ---------------------------------------------------------------- 入口

# 被 dot-source 时（单测/调试）只加载函数，不启动逻辑
if ($MyInvocation.InvocationName -eq '.') { return }

switch ($true) {
    $Status.IsPresent {
        if (Test-Path -LiteralPath $script:PidPath) {
            $dp = (Get-Content -LiteralPath $script:PidPath -Raw).Trim()
            $proc = Get-Process -Id ([int]$dp) -ErrorAction SilentlyContinue
            if ($proc) { Write-Host "守护进程在运行: pid=$dp" -ForegroundColor Green; break }
        }
        Write-Host '守护进程没有在运行' -ForegroundColor Yellow
        break
    }
    $List.IsPresent {
        Show-PlaybackList -Snapshot (Get-Snapshot) -Cfg $script:Cfg
        break
    }
    ($TestPauseSec -gt 0) {
        Invoke-SelfTest -Seconds $TestPauseSec -Cfg $script:Cfg
        break
    }
    $Once.IsPresent {
        $snap = Get-Snapshot
        Show-PlaybackList -Snapshot $snap -Cfg $script:Cfg
        $hits = @(Get-VideoHits -Snapshot $snap -Cfg $script:Cfg -HitSince @{} | Where-Object { $_.Sustained })
        $mt = Get-MusicTargets -Snapshot $snap -Cfg $script:Cfg
        if ($hits.Count -gt 0 -and $mt.IsPlaying) {
            $acts = @(Invoke-PauseMusic -Snapshot $snap -Cfg $script:Cfg -DryRun:$DryRun)
            Write-Host ("已执行暂停动作 {0} 条（DryRun={1}）" -f $acts.Count, [bool]$DryRun) -ForegroundColor Yellow
        } else {
            Write-Host '本轮无需动作' -ForegroundColor DarkGray
        }
        break
    }
    default {
        Start-Monitor -Cfg $script:Cfg -DryRun:$DryRun -DurationSec $DurationSec
    }
}

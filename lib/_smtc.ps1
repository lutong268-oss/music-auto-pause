# _smtc.ps1 -- 全局媒体控制(SMTC)访问层
# 作用：枚举"系统里所有注册了媒体会话的播放源"，并对其下发 暂停/播放 指令。
# 说明：只在 Windows PowerShell 5.1 下可用（走 .NET Framework 的 WinRT 投影）。
if (-not $script:SmtcReady) {
    Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null

    $script:AsTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
        })[0]

    [void][Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime]
    [void][Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime]
    [void][Windows.Media.Control.GlobalSystemMediaTransportControlsSessionPlaybackInfo, Windows.Media.Control, ContentType = WindowsRuntime]

    $script:SmtcManager = $null
    $script:SmtcManagerAt = [datetime]::MinValue
    $script:SmtcReady = $true
}

function Wait-WinRt {
    <#  把 WinRT 的 IAsyncOperation<T> 同步等待成 .NET 值，最多等 3 秒  #>
    param([object]$Operation, [Type]$ResultType)
    $task = $script:AsTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    [void]$task.Wait(3000)
    if (-not $task.IsCompleted) { throw 'WinRT 调用超时' }
    $task.Result
}

function Get-SmtcManager {
    # 管理器对象是活的，但久了会错过某些应用的注册，定期重建一次更稳
    $stale = ((Get-Date) - $script:SmtcManagerAt).TotalSeconds -gt 60
    if (-not $script:SmtcManager -or $stale) {
        $script:SmtcManager = Wait-WinRt ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
        $script:SmtcManagerAt = Get-Date
    }
    $script:SmtcManager
}

function Get-SmtcSession {
    <#  返回当前所有媒体会话的快照对象：
        AppId / Status(Playing|Paused|Stopped|...) / PlaybackType / Title / Artist / Raw(SMTC 会话对象)  #>
    param([switch]$SkipProperties)

    $mgr = Get-SmtcManager
    $out = @()
    foreach ($raw in $mgr.GetSessions()) {
        $status = 'Unknown'; $pType = ''; $title = ''; $artist = ''
        try {
            $info = $raw.GetPlaybackInfo()
            $status = $info.PlaybackStatus.ToString()
            if ($info.PlaybackType) { $pType = $info.PlaybackType.ToString() }
        } catch { }
        if (-not $SkipProperties) {
            try {
                $props = Wait-WinRt ($raw.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
                if ($props) { $title = $props.Title; $artist = $props.Artist }
            } catch { }
        }
        $out += [pscustomobject]@{
            AppId        = $raw.SourceAppUserModelId
            Status       = $status
            PlaybackType = $pType
            Title        = $title
            Artist       = $artist
            Raw          = $raw
        }
    }
    $out
}

function Invoke-SmtcCommand {
    <#  对指定 SMTC 会话下发 Pause / Play / Toggle，返回是否成功  #>
    param(
        [Parameter(Mandatory)][object]$Session,
        [Parameter(Mandatory)][ValidateSet('Pause', 'Play', 'Toggle')][string]$Action
    )
    try {
        switch ($Action) {
            'Pause' { return [bool](Wait-WinRt $Session.TryPauseAsync() ([bool])) }
            'Play' { return [bool](Wait-WinRt $Session.TryPlayAsync() ([bool])) }
            'Toggle' { return [bool](Wait-WinRt $Session.TryTogglePlayPauseAsync() ([bool])) }
        }
    } catch { return $false }
    return $false
}

# probe-smtc.ps1 -- 探针：列出当前所有 SMTC 媒体会话（Windows 全局媒体控制）
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null
$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
        $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]

function Await($op, $type) {
    $t = $asTaskGeneric.MakeGenericMethod($type).Invoke($null, @($op))
    $t.Wait(-1) | Out-Null
    $t.Result
}

[Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager, Windows.Media.Control, ContentType = WindowsRuntime] | Out-Null
[Windows.Media.Control.GlobalSystemMediaTransportControlsSession, Windows.Media.Control, ContentType = WindowsRuntime] | Out-Null
[Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties, Windows.Media.Control, ContentType = WindowsRuntime] | Out-Null

$mgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
$sessions = $mgr.GetSessions()
Write-Host ("session count = {0}" -f $sessions.Count)

$i = 0
foreach ($s in $sessions) {
    $info = $null; $props = $null
    try { $info = $s.GetPlaybackInfo() } catch { }
    try { $props = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties]) } catch { }
    [pscustomobject]@{
        Idx      = $i
        AppId    = $s.SourceAppUserModelId
        Status   = if ($info) { $info.PlaybackStatus.ToString() } else { '?' }
        Type     = if ($info) { $info.PlaybackType.ToString() } else { '?' }
        Title    = if ($props) { $props.Title } else { '' }
        Artist   = if ($props) { $props.Artist } else { '' }
        TitleBtn = if ($info -and $info.Controls) { $info.Controls.IsPauseEnabled } else { $null }
    } | Format-List
    $i++
}

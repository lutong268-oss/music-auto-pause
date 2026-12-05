# probe-mute.ps1 -- 探针：验证 SetMute / GetMute 往返是否生效（选一个不出声的进程）
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
. "$PSScriptRoot\..\lib\_wasapi.ps1"

$all = [Wasapi]::Enumerate()
$target = $all | Where-Object { $_.ProcessId -gt 0 -and $_.Peak -lt 0.0001 } | Select-Object -First 1
if (-not $target) { Write-Host '没有可用于测试的静默会话'; exit 1 }

Write-Host ("测试目标: pid={0} name={1} 初始 Muted={2}" -f $target.ProcessId, $target.ProcessName, $target.Muted)

$n = [Wasapi]::SetMute($target.ProcessId, $null, $true)
$after = [Wasapi]::Enumerate() | Where-Object { $_.ProcessId -eq $target.ProcessId -and $_.SessionIdentifier -eq $target.SessionIdentifier }
Write-Host ("SetMute(true) 命中 {0} 个会话 -> Muted={1}" -f $n, $after.Muted)

Start-Sleep -Milliseconds 300
$n2 = [Wasapi]::SetMute($target.ProcessId, $null, $false)
$after2 = [Wasapi]::Enumerate() | Where-Object { $_.ProcessId -eq $target.ProcessId -and $_.SessionIdentifier -eq $target.SessionIdentifier }
Write-Host ("SetMute(false) 命中 {0} 个会话 -> Muted={1}" -f $n2, $after2.Muted)

Write-Host '--- 会话标识键（判断系统声音用）---'
$all | Select-Object ProcessId, ProcessName, State, @{n='Flag';e={ if ($_.ProcessId -le 0) {'PID0'} elseif ($_.SessionIdentifier -match '\|#') {'HASH'} else {'normal'} }} | Format-Table -AutoSize

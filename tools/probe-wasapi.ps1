# probe-wasapi.ps1 -- 探针：用 WASAPI 枚举"每个进程的真实音频输出"（峰值/静音/会话数）
$ErrorActionPreference = 'Stop'

$cs = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class WasapiSession {
    public int ProcessId;
    public string ProcessName;
    public string DisplayName;
    public string SessionIdentifier;
    public float Peak;
    public bool Muted;
    public int State;          // 0=Inactive 1=Active 2=Expired
    public bool SystemSounds;
}

public static class Wasapi {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorComObject { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        int NotImpl1();
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams,
                     [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionManager2 {
        int NotImpl1();                       // GetAudioSessionControl
        int NotImpl2();                       // GetSimpleAudioVolume
        int GetSessionEnumerator(out IAudioSessionEnumerator SessionEnum);
        int NotImpl3();                       // RegisterSessionNotification
        int NotImpl4();                       // UnregisterSessionNotification
        int NotImpl5();                       // RegisterDuckNotification
        int NotImpl6();                       // UnregisterDuckNotification
    }

    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionEnumerator {
        int GetCount(out int SessionCount);
        int GetSession(int SessionCount, out IAudioSessionControl Session);
    }

    [ComImport, Guid("F4B1A599-7266-4319-A8CA-E70ACB11E8CD"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl {
        int GetState(out int pRetVal);
        int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
        int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
        int GetGroupingParam(out Guid pRetVal);
        int SetGroupingParam(ref Guid GroupingParam, ref Guid EventContext);
        int RegisterAudioSessionNotification(IntPtr NewNotifications);
        int UnregisterAudioSessionNotification(IntPtr NewNotifications);
    }

    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl2 {
        int GetState(out int pRetVal);
        int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
        int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string Value, ref Guid EventContext);
        int GetGroupingParam(out Guid pRetVal);
        int SetGroupingParam(ref Guid GroupingParam, ref Guid EventContext);
        int RegisterAudioSessionNotification(IntPtr NewNotifications);
        int UnregisterAudioSessionNotification(IntPtr NewNotifications);
        int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string pRetVal);
        int GetProcessId(out int pRetVal);
        int IsSystemSoundsSession();
        int SetDuckingPreference(bool optOut);
    }

    [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioMeterInformation {
        int GetPeakValue(out float pfPeak);
        int NotImpl1(); int NotImpl2(); int NotImpl3(); int NotImpl4();
    }

    [ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface ISimpleAudioVolume {
        int SetMasterVolume(float fLevel, ref Guid EventContext);
        int GetMasterVolume(out float pfLevel);
        int SetMute(bool bMute, ref Guid EventContext);
        int GetMute(out bool pbMute);
    }

    static IAudioSessionEnumerator GetEnumerator() {
        var devEnum = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDevice dev;
        int hr = devEnum.GetDefaultAudioEndpoint(0 /*eRender*/, 1 /*eMultimedia*/, out dev);
        if (hr != 0) Marshal.ThrowExceptionForHR(hr);
        Guid iid = typeof(IAudioSessionManager2).GUID;
        object o;
        hr = dev.Activate(ref iid, 23 /*CLSCTX_ALL*/, IntPtr.Zero, out o);
        if (hr != 0) Marshal.ThrowExceptionForHR(hr);
        IAudioSessionEnumerator e;
        hr = ((IAudioSessionManager2)o).GetSessionEnumerator(out e);
        if (hr != 0) Marshal.ThrowExceptionForHR(hr);
        return e;
    }

    public static WasapiSession[] Enumerate() {
        var list = new List<WasapiSession>();
        var en = GetEnumerator();
        int n;
        en.GetCount(out n);
        for (int i = 0; i < n; i++) {
            IAudioSessionControl ctl;
            if (en.GetSession(i, out ctl) != 0 || ctl == null) continue;
            var c2 = ctl as IAudioSessionControl2;
            var s = new WasapiSession();
            try {
                if (c2 != null) {
                    int pid; c2.GetProcessId(out pid); s.ProcessId = pid;
                    string sid; c2.GetSessionIdentifier(out sid); s.SessionIdentifier = sid;
                    s.SystemSounds = (c2.IsSystemSoundsSession() == 0);
                }
                int st; ctl.GetState(out st); s.State = st;
                string dn; try { ctl.GetDisplayName(out dn); s.DisplayName = dn; } catch { }
            } catch { }
            var meter = ctl as IAudioMeterInformation;
            if (meter != null) { float p; if (meter.GetPeakValue(out p) == 0) s.Peak = p; }
            var vol = ctl as ISimpleAudioVolume;
            if (vol != null) { bool m; Guid g = Guid.Empty; if (vol.GetMute(out m) == 0) s.Muted = m; }
            if (s.ProcessId > 0) {
                try { s.ProcessName = System.Diagnostics.Process.GetProcessById(s.ProcessId).ProcessName; }
                catch { s.ProcessName = "(exited)"; }
            }
            list.Add(s);
        }
        return list.ToArray();
    }

    // 只改目标进程（或指定会话）的静音状态，其他会话不动
    public static int SetMute(int pid, string sessionId, bool mute) {
        int changed = 0;
        var en = GetEnumerator();
        int n; en.GetCount(out n);
        for (int i = 0; i < n; i++) {
            IAudioSessionControl ctl;
            if (en.GetSession(i, out ctl) != 0 || ctl == null) continue;
            var c2 = ctl as IAudioSessionControl2;
            if (c2 == null) continue;
            int spid; c2.GetProcessId(out spid);
            if (spid != pid) continue;
            if (!string.IsNullOrEmpty(sessionId)) {
                string sid; c2.GetSessionIdentifier(out sid);
                if (sid != sessionId) continue;
            }
            var vol = ctl as ISimpleAudioVolume;
            if (vol == null) continue;
            Guid g = Guid.Empty;
            if (vol.SetMute(mute, ref g) == 0) changed++;
        }
        return changed;
    }
}
'@

Add-Type -TypeDefinition $cs -Language CSharp | Out-Null

$t0 = Get-Date
$sessions = [Wasapi]::Enumerate()
$ms = ((Get-Date) - $t0).TotalMilliseconds
Write-Host ("WASAPI 会话数 = {0}   枚举耗时 {1:N0} ms" -f $sessions.Count, $ms)
$sessions |
    Sort-Object -Property Peak -Descending |
    Select-Object ProcessId, ProcessName, State, @{n = 'Peak'; e = { '{0:F4}' -f $_.Peak } }, Muted, SystemSounds, SessionIdentifier |
    Format-Table -AutoSize

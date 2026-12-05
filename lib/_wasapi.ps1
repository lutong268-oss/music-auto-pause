# _wasapi.ps1 -- WASAPI 互操作库：枚举"谁在真的出声"、按进程静音/取消静音
# 只依赖系统自带 .NET，无需第三方模块。
if (-not ('Wasapi' -as [type])) {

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
    public int State;            // 0=Inactive 1=Active 2=Expired
    public bool IsSystemSounds;  // 由会话标识/PID 推断，见 PowerShell 侧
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
        int NotImpl1();   // GetAudioSessionControl
        int NotImpl2();   // GetSimpleAudioVolume
        int GetSessionEnumerator(out IAudioSessionEnumerator SessionEnum);
        int NotImpl3();   // RegisterSessionNotification
        int NotImpl4();   // UnregisterSessionNotification
        int NotImpl5();   // RegisterDuckNotification
        int NotImpl6();   // UnregisterDuckNotification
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

    // 进程名缓存：GetProcessById 每次 ~1ms，8 个会话就是 8ms；PID 复用靠 30 秒 TTL 兜底
    static Dictionary<int, string> _nameCache = new Dictionary<int, string>();
    static Dictionary<int, long> _nameAt = new Dictionary<int, long>();

    static string ProcessNameOf(int pid) {
        long now = DateTime.UtcNow.Ticks;
        string n; long at;
        if (_nameCache.TryGetValue(pid, out n) && _nameAt.TryGetValue(pid, out at)
            && (now - at) < 30L * TimeSpan.TicksPerSecond) return n;
        try { n = System.Diagnostics.Process.GetProcessById(pid).ProcessName; }
        catch { n = "(exited)"; }
        _nameCache[pid] = n; _nameAt[pid] = now;
        return n;
    }

    // 枚举默认播放设备上的全部音频会话；Peak 为瞬时峰值(0..1)
    public static WasapiSession[] Enumerate() {
        var list = new List<WasapiSession>();
        IAudioSessionEnumerator en;
        try { en = GetEnumerator(); } catch { return list.ToArray(); }
        int n; en.GetCount(out n);
        for (int i = 0; i < n; i++) {
            IAudioSessionControl ctl;
            if (en.GetSession(i, out ctl) != 0 || ctl == null) continue;
            var s = new WasapiSession();
            try {
                var c2 = ctl as IAudioSessionControl2;
                if (c2 != null) {
                    int pid; c2.GetProcessId(out pid); s.ProcessId = pid;
                    string sid; c2.GetSessionIdentifier(out sid); s.SessionIdentifier = sid;
                }
                int st; ctl.GetState(out st); s.State = st;
                string dn; if (ctl.GetDisplayName(out dn) == 0) s.DisplayName = dn;
            } catch { }
            var meter = ctl as IAudioMeterInformation;
            if (meter != null) { float p; if (meter.GetPeakValue(out p) == 0) s.Peak = p; }
            var vol = ctl as ISimpleAudioVolume;
            if (vol != null) { bool m; if (vol.GetMute(out m) == 0) s.Muted = m; }
            if (s.ProcessId > 0) {
                s.ProcessName = ProcessNameOf(s.ProcessId);
            }
            list.Add(s);
        }
        return list.ToArray();
    }

    // 只动目标进程（可再按会话标识收窄）的静音状态；返回生效的会话数
    public static int SetMute(int pid, string sessionId, bool mute) {
        int changed = 0;
        IAudioSessionEnumerator en;
        try { en = GetEnumerator(); } catch { return changed; }
        int n; en.GetCount(out n);
        for (int i = 0; i < n; i++) {
            IAudioSessionControl ctl;
            if (en.GetSession(i, out ctl) != 0 || ctl == null) continue;
            var c2 = ctl as IAudioSessionControl2;
            if (c2 == null) continue;
            int spid; if (c2.GetProcessId(out spid) != 0 || spid != pid) continue;
            if (!string.IsNullOrEmpty(sessionId)) {
                string sid; if (c2.GetSessionIdentifier(out sid) != 0 || sid != sessionId) continue;
            }
            var vol = ctl as ISimpleAudioVolume;
            if (vol == null) continue;
            Guid g = Guid.Empty;
            if (vol.SetMute(mute, ref g) == 0) changed++;
        }
        return changed;
    }

    // WM_APPCOMMAND：给指定进程主窗口发"播放/暂停/下一首"等媒体命令
    [DllImport("user32.dll", CharSet = CharSet.Auto)]
    static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam,
                                            uint fuFlags, uint uTimeout, out IntPtr lpdwResult);

    public static bool SendMediaCommand(int pid, int appCommand) {
        try {
            var p = System.Diagnostics.Process.GetProcessById(pid);
            IntPtr h = p.MainWindowHandle;
            if (h == IntPtr.Zero) return false;
            IntPtr res;
            IntPtr lparam = (IntPtr)(appCommand << 16);
            IntPtr r = SendMessageTimeout(h, 0x0319 /*WM_APPCOMMAND*/, IntPtr.Zero, lparam, 0x0002 /*SMTO_ABORTIFHUNG*/, 1000, out res);
            return r != IntPtr.Zero;
        } catch { return false; }
    }
}
'@

    Add-Type -TypeDefinition $cs -Language CSharp | Out-Null
}

function Get-WasapiSession {
    <#  返回默认输出设备上所有音频会话，附带系统声音标记  #>
    $list = [Wasapi]::Enumerate()
    foreach ($s in $list) {
        $s.IsSystemSounds = ($s.ProcessId -le 0) -or ($s.SessionIdentifier -like '*|#*')
        $s
    }
}

function Set-ProcessMute {
    param([int]$ProcessId, [string]$SessionId, [bool]$Mute)
    [Wasapi]::SetMute($ProcessId, $SessionId, $Mute)
}

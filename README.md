# MusicAutoPause — 视频一出声，音乐自动停

> Windows 小工具：你在听歌，一旦开始放视频（浏览器、B 站客户端、PotPlayer、VLC 都算），
> 音乐自动暂停；视频停下 3 秒后，音乐自动从原位置续播。
>
> **English:** A zero-dependency Windows daemon that pauses your music player the moment a video starts
> making sound, and resumes it when the video ends. Built on the OS media session API (SMTC) plus WASAPI
> audio-session inspection — no Python, no Node, no runtime to install.

```
[17:19:05.123] INFO  已暂停音乐（SMTC）: QQMusic.exe《Love In The Dark》
[17:19:12.456] INFO  已续播音乐（SMTC）: QQMusic.exe
```

---

## 为什么不是"装一个现成的"

这类需求社区里只有零散的小工具：`auto-duck-bgm` 只会压低音量不会暂停，`spotify-interlude` 只认 Spotify
还要走账号 OAuth，Linux 上的 `pww` 用的是 playerctl。没有一个能同时满足：多播放器、不装运行时、认中文 App。
所以这里直接用系统自带接口写了一个。

## 原理

### 检测：两路互补

| 通道 | 拿到什么 | 覆盖 |
|---|---|---|
| **SMTC 全局媒体控制**<br>`Windows.Media.Control` | 系统里每个注册了媒体会话的播放源：AppId、播放状态、曲目名，并且能直接下发暂停指令 | 浏览器（Edge/Chrome）、B 站/爱奇艺客户端、Spotify/QQ音乐/网易云 |
| **WASAPI 音频会话**<br>`IAudioSessionManager2` | 默认输出设备上"谁在真的出声"：按进程给实时峰值、是否静音 | 不响应媒体键的老播放器，以及判断"到底有没有真的在响" |

判定要求**双证据**：SMTC 说 Playing **并且**这个应用真的在出声，才算视频。
这一条专门解决"后台挂着静音的网课"——静音页面照样报 `Playing`，但没有音频输出，不应按掉音乐。

### 本地视频：认文件，不认软件

只靠 `videoApps` 名单的话，换个播放器（夸克、电影和电视、迅雷影音…）就漏了。所以音频通路的判据是三级证据任取其一：

1. 进程名在 `videoApps` 名单里（快，最常见）
2. 进程**命令行里带着视频文件路径**——双击本地视频打开时就是这样，`"…\quark.exe" --single-argument "D:\movie.mkv"`
3. 进程**窗口标题里带着视频文件名**——文件对话框/拖拽打开、播放器单实例复用文件的情况

进程名、标题都来自 20 秒缓存的轻量查询，只在"有个陌生进程在出声"时才触发，平时不额外花 CPU。
游戏不会命中：既不在名单里，命令行/标题里也没有 `.mp4` 这类扩展名。

### 处置：三档降级

| 档 | 手段 | 说明 |
|---|---|---|
| 1 | `session.TryPauseAsync()` | 音乐 App 自己按暂停，恢复时从原位置续播 |
| 2 | `WM_APPCOMMAND` 媒体键 | 播放器不认 SMTC 时，直接给它主窗口发暂停命令，不误伤别的程序 |
| 3 | `ISimpleAudioVolume::SetMute` | 兜底：只静音这个 App 的音频会话 |

上一档成功就不往下做。暂停后 1.5 秒复核（判据是**还听不听得见**，不是 SMTC 状态——它会滞后），
真没停住才升级静音。

### 礼貌处理

- 视频期间你手动把音乐放回来 → 判定为用户意图，本次视频内不再干预。
- 守护退出/被关掉时，如果音乐还停着，先放回来再走。
- 单实例保护：重复启动直接退出。

## 安装

```powershell
git clone <this-repo> music-auto-pause
cd music-auto-pause
# 注册开机自启（启动文件夹快捷方式）+ 立刻启动
powershell -NoProfile -ExecutionPolicy Bypass -File .\bin\install.ps1
```

只想手动跑一次：双击 `run-hidden.vbs`（无窗口）。

> 本机执行策略可能是 `Restricted`，所以命令都带 `-ExecutionPolicy Bypass`；`.vbs` 里已经写死。

## 用法

```powershell
# 看识别得对不对（不改动任何东西）
powershell -NoProfile -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -List

# 自检：找到正在播放的音乐，暂停 N 秒后恢复
powershell -NoProfile -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -TestPauseSec 3

# 前台常驻，能看见每条判定
powershell -NoProfile -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1

# 只观察不动手
powershell -NoProfile -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -DurationSec 20 -DryRun

# 守护在不在
powershell -NoProfile -ExecutionPolicy Bypass -File .\MusicAutoPause.ps1 -Status

# 停掉并取消自启
powershell -NoProfile -ExecutionPolicy Bypass -File .\bin\uninstall.ps1
```

## 配置（`config.json`，改完重启守护生效）

| 键 | 默认 | 含义 |
|---|---|---|
| `mode` | `hybrid` | 判定模式，见下 |
| `musicApps` | QQMusic / cloudmusic / Spotify … | 认哪些进程是"音乐"，子串匹配、不区分大小写 |
| `videoApps` | msedge / chrome / quark / vlc / PotPlayer … | 音频通路的"第一级证据"；不在名单里的靠命令行/标题识别 |
| `ignoreApps` | 微信 / 系统声音 / 终端 … | 永远不算视频源 |
| `pollMs` | 150 | 快档：查 SMTC |
| `audioPollMs` | 300 | 慢档：查 WASAPI（带进程名缓存后 ~4ms） |
| `triggerDelayMs` | 300 | 视频持续多久才动手 |
| `videoSustainMs` | 1000 | 音频通路要求持续出声多久 |
| `resumeDelaySec` | 3 | 视频停多久后恢复音乐 |
| `resumeMusic` | true | 关掉就只暂停不续播 |
| `pauseMethod` | `auto` | 可强制 `smtc` / `appcmd` / `mute` 单一通道 |
| `audioPeakThreshold` | 0.002 | 峰值阈值，低于它算没出声 |
| `requireAudioForVideo` | true | **必须真有声才算视频**（关掉就回到"只看 SMTC 状态"） |
| `localVideoRegex` | `\.(mp4|mkv|avi|…)` | "命令行/标题里出现这些扩展名就当视频"的匹配式 |

`mode`：

- `hybrid`（默认）：SMTC 里非音乐应用 Playing **且有声音** → 视频；音频通路的进程要么在 `videoApps` 里，要么命令行/标题带着视频文件名。
  游戏、语音、网页提示音不会误暂停。
- `strict`：只看 SMTC（同样要求有声）。
- `audio`：只看谁在出声，任何非音乐进程都算（不推荐）。
- `whitelist`：两条通路都只认 `videoApps`。

## 成本

| 指标 | 实测 |
|---|---|
| CPU（静置：音乐在放 + 一个静音页面在播） | ~3.3% 单核 |
| 内存 | ~110 MB（`powershell.exe` 宿主本身） |
| 检测延迟 | SMTC 通路 ~0.3–0.5 s；纯音频通路 ~1.7 s（实测） |

## 开发/测试

```powershell
# 判定逻辑单测（29 项，纯数据驱动，不碰真实播放）
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\test-logic.ps1

# 假视频源：0.5Hz 亚音频，人耳听不见但 WASAPI 峰值表读得到，用来端到端验证
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\simulate-video.ps1 -Seconds 8

# 单轮检测耗时
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\bench-snapshot.ps1
```

### 两个踩过的坑

1. **`.ps1` 必须存成 UTF-8 with BOM**。Windows PowerShell 5.1 读无 BOM 的 UTF-8 会按 ANSI(GBK) 解码，
   中文注释的字节会把紧随其后的引号/花括号吃掉，报一堆莫名其妙的语法错误。`tools\Set-Utf8Bom.ps1` 批量修。
2. **判断 BOM 不能用 `StartsWith`**——U+FEFF 在文化敏感比较里是可忽略字符，永远返回 True。要用 `[int]$s[0] -eq 0xFEFF`。

## 已知限制

1. 必须用 **Windows PowerShell 5.1**（`powershell.exe`）。WinRT 的媒体控制只在 .NET Framework 的 WinRT
   投影下可用，PowerShell 7 需要额外的 `Microsoft.Windows.SDK.NET`，这里刻意不引入。
2. WASAPI **独占模式**的播放器（部分 Hi-Fi 播放器）在系统层看不到音频会话，检测不到。
3. 同时开两个音乐 App 时，以 SMTC 会话那个为准。

## License

MIT

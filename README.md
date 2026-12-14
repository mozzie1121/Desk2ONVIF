# Media Relay

Media Relay 是一个 Windows 媒体转发程序：采集桌面显示器或摄像头画面，编码为
H.264，通过 RTSP 和 ONVIF Profile S 提供给 NVR，并提供本机 Web 控制台。

本仓库基于开源项目 [Desk2ONVIF](https://github.com/Antruly/Desk2ONVIF)
v0.3.4 修改。当前发行形态的重点是：

- 可执行文件统一命名为 `mediarelay.exe`，不再在进程名中体现原项目或业务字段。
- Windows 服务内部名为 `MediaRelayService`，显示名为 `Media Relay Service`，
  描述为 `Media Streaming Service`。
- 发布简体中文 Inno 安装程序 `MediaRelay_Setup_<版本>.exe`，带配置向导、服务
  安装、开始菜单入口和标准卸载程序；同时保留便携压缩包。
- 安装器默认注册 `MediaRelayService`，卸载时先停止并注销服务，再清理程序；
  交互式卸载可选择保留配置。
- 使用独立的中性图标和 EXE 版本信息；发布者信息和数字签名应继续反映真实组织。

## 主要能力

- DXGI 桌面采集、可选鼠标指针合成，以及 USB / 内置摄像头通道。
- libx264 主码流与子码流；可选 NVIDIA NVENC、Intel QSV、AMD AMF 和
  Media Foundation 编码器，打不开时回退软件编码。
- Live555 RTSP，默认启用 Digest 鉴权；ONVIF Profile S、WS-Discovery、设备管理、
  媒体、事件、OSD 与时间同步接口。
- WASAPI 本机声音或麦克风、AAC 音频、浏览器 fMP4 预览、MJPEG 快照与 MP4 录制。
- Web 配置热更新、多通道、NTP、审计日志、DXGI 设备切换后的自恢复。

## 运行

推荐从 GitHub Actions 的 Artifacts 或 Release 获取
`MediaRelay_Setup_<版本>.exe`，双击后按向导选择端口、监听范围和管理员口令。
安装器默认注册并启动完整服务，不需要再运行部署脚本。

便携运行则获取
`MediaRelay-<版本>-win64.zip`，解压后进入带版本号的顶层目录。

前台便携运行：

```powershell
.\start.bat
```

只允许本机 Web 控制台访问：

```powershell
.\start-local.bat
```

程序默认提供 `http://127.0.0.1:8080/`。首次使用后立即更换公开的出厂口令
`admin/admin`。需要 NVR 在局域网访问时，使用包内的 `firewall-print.bat` 查看
规则，或以管理员身份运行 `firewall-allow.bat`。

## 脚本部署与手动服务模式

安装器已经完成部署；以下方式用于便携包或自定义自动化。以管理员身份打开
64 位 PowerShell，进入便携包目录后运行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy-service.ps1
```

或者直接双击包内的 `deploy-service.bat`。它会自动请求管理员权限、执行同一脚本，
并保留结果窗口。需要自定义安装路径、端口或账号时，仍使用 PowerShell 命令传参。

脚本会复制到 `C:\Program Files\MediaRelay`、设置 `C:\ProgramData\MediaRelay`
的受限目录权限，安全录入管理口令，写入一份 Web、RTSP、ONVIF 全部启用的配置，
再注册并启动服务。成功后还会实际探测 Web、ONVIF 和 RTSP。可通过
`-InstallDir`、`-ConfigDir`、`-CaptureUser`、`-HttpHost`、`-HttpPort`、
`-RtspPort` 和 `-NoStart` 调整默认值；重复执行可更新同一安装目录。

也可以进入程序目录后手动注册：

```powershell
$cfg = "$env:ProgramData\MediaRelay\config.json"
.\mediarelay.exe --service install --config $cfg --start
```

服务本身运行在 Session 0，会为当前登录用户启动一个 `mediarelay.exe` 工作进程，
由它采集交互桌面并运行 RTSP、ONVIF 与 Web。**未登录时服务不会采集桌面，锁屏
会话也不在采集范围内。**

```powershell
.\mediarelay.exe --service status
.\mediarelay.exe --service stop
.\mediarelay.exe --service start
.\mediarelay.exe --service uninstall
```

`--service uninstall` 只停止并注销 `MediaRelayService`，不会删除程序目录、配置
或日志。便携包没有卸载界面；数据清理由管理员按部署策略执行。

配置文件默认位置：

- 普通命令行：`%APPDATA%\MediaRelay\config.json`
- `start.bat` 便携模式：EXE 同目录的 `config.json`
- 服务模式：注册服务时由 `--config` 显式指定的绝对路径

主日志名为 `mediarelay.log`；服务看门狗日志为同目录下的 `service.log`，审计
日志位于 `logs\`。详见 [发行包说明](packaging/README-release.md) 和
`mediarelay.exe --help`。

## 构建与验证

构建环境是 MSYS2 MinGW64、CMake、Ninja、Node.js 与 7-Zip。依赖供给和打包入口：

```powershell
.\scripts\fetch_ffmpeg.ps1
.\scripts\build_live555.ps1
.\scripts\fetch_uvcpp.ps1 -Source <libuvcpp 源码目录> -BuildDir <全量构建目录>
.\scripts\package.ps1 -NoBump
.\scripts\verify_portable.ps1
```

主力流水线是 [Windows 构建与发布](.github/workflows/windows-release.yml)。分支
推送、pull request 和手动运行都会在 GitHub Actions 的 Windows runner 上构建
便携包并执行验收；推送 `v*` 标签时额外创建 Release。流水线不再安装或调用 Inno
Setup。

`docs/ENGINEERING.md` 保留了原项目的大量协议、采集和测试设计记录；其中旧的
安装器描述属于历史背景，以当前 README、打包脚本和工作流为准。

## 许可与来源

原项目源码采用 MIT；本项目保留 [LICENSE](LICENSE) 中的原始版权声明。发行包
链接带 `--enable-libx264` 的 FFmpeg 构建，因此随包二进制按 GPL-3.0-or-later
分发，必须履行对应源码提供义务。完整依赖与许可说明见
[packaging/THIRD-PARTY.md](packaging/THIRD-PARTY.md) 和
[LICENSE-GPL-3.0.txt](LICENSE-GPL-3.0.txt)。

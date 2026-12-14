# Media Relay

Media Relay 把本机桌面或摄像头画面编码为 H.264，通过 RTSP 和 ONVIF
提供给 NVR。Web 控制台用于预览和配置。

本发行包只提供便携目录，不包含安装器、卸载器、桌面快捷方式或开始菜单项。
服务通过自带命令行注册和移除。

## 快速使用

解压整个压缩包，进入 `MediaRelay-<版本>-win64`：

```powershell
.\start.bat
```

`start.bat` 使用程序同目录的 `config.json`，没有该文件时以默认值启动，保存设置
时再创建。浏览器打开 `http://127.0.0.1:8080/`；需要 NVR 从局域网访问时，按
防火墙脚本的提示放行端口。

只允许本机访问 Web 时运行 `start-local.bat`。它把 Web 监听地址设为
`127.0.0.1`，不会把控制台暴露给局域网。

## 作为服务运行

推荐用以管理员身份打开的 64 位 PowerShell 运行包内脚本：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\deploy-service.ps1
```

也可以直接双击包内的 `deploy-service.bat`。它会自动请求管理员权限，调用同一个
部署脚本，并在结束或失败时保留窗口供查看。批处理使用默认安装参数；要指定目录、
端口或账号时，使用上面的 PowerShell 命令传参。

脚本会把当前目录复制到 `C:\Program Files\MediaRelay`，把配置目录设为
`C:\ProgramData\MediaRelay`，只给 SYSTEM、管理员和当前登录账户相应权限，然后
安全录入 Web / ONVIF 管理口令并写入一份 Web、RTSP、ONVIF 全部启用的配置，最后
注册并启动服务。启动后脚本会实际探测 Web 首页、ONVIF
`GetSystemDateAndTime` 和 RTSP `OPTIONS`，不是只检查服务状态。

重复运行脚本可更新同目录中的程序；旧服务指向其他目录时脚本会停止并提示先清理，
避免产生两个自启动服务。已有配置会先备份为 `config.json.bak-deploy`，其中自定义
端口、账号和强口令会保留。可用 `-InstallDir`、`-ConfigDir`、`-CaptureUser`、
`-HttpHost`、`-HttpPort`、`-RtspPort` 和 `-NoStart` 调整默认行为。

也可以直接手动注册：

```powershell
$cfg = "$env:ProgramData\MediaRelay\config.json"
.\mediarelay.exe --service install --config $cfg --start
```

服务内部名是 `MediaRelayService`，显示名是 `Media Relay Service`。它使用
LocalSystem 注册，并在当前登录用户的桌面会话中启动 `mediarelay.exe` 工作进程；
未登录或只有锁屏会话时不会采集桌面。

常用管理命令：

```powershell
.\mediarelay.exe --service status
.\mediarelay.exe --service stop
.\mediarelay.exe --service start
.\mediarelay.exe --service uninstall
```

`install/start/stop/uninstall` 需要管理员权限，程序会在必要时请求 UAC。
`uninstall` 只停止并注销服务，不删除程序文件、配置和日志；这些数据需要管理员
按保留策略自行清理。注销服务时程序不会向桌面或开始菜单创建任何入口。

## 配置和安全

- 命令行运行默认配置在 `%APPDATA%\MediaRelay\config.json`，便携启动在 EXE
  同目录，服务模式使用 `--config` 指定的路径。
- 便携直接启动的出厂 Web / ONVIF 口令仍是公开的 `admin/admin`。部署脚本的
  首次运行会要求设置至少 8 位的非默认口令，并同时写入 Web 与 ONVIF 配置。
- 服务配置文件必须位于服务账户和交互用户均可访问的路径。若服务无法保存网页
  上的配置，先检查该目录的 NTFS 权限。
- 日志与配置位于同一目录：主日志是 `mediarelay.log`，服务看门狗日志是
  `service.log`，审计日志在 `logs\`。

## 文件说明

| 文件 | 用途 |
|---|---|
| `mediarelay.exe` | 主程序；前台运行、服务运行、命令行管理共用此可执行文件 |
| `web\dist\` | 内嵌式 Web 控制台静态文件，必须与 EXE 保持相对位置 |
| `start.bat` / `start.ps1` | 便携前台启动 |
| `start-local.bat` | 仅本机 Web 的前台启动 |
| `deploy-service.ps1` | 管理员部署/更新服务，设置目录权限并校验注册结果 |
| `deploy-service.bat` | 一键请求管理员权限并调用部署脚本 |
| `service-start.bat` / `service-stop.bat` / `service-status.bat` | 服务状态辅助入口 |
| `firewall-allow.bat` / `firewall-print.bat` | 打印或添加 RTSP、Web、WS-Discovery 防火墙规则 |
| `list-displays.bat` / `selfcheck.bat` | 查看可采集显示器 / 运行依赖自检 |

完整参数见 `mediarelay.exe --help`。

## 许可

仓库源码使用 MIT；本压缩包中的可执行文件因链接带 x264 的 FFmpeg 构建而按
GPL-3.0-or-later 分发。分发二进制时请一并履行 GPL 的对应源码提供义务。完整
第三方清单见 `THIRD-PARTY.md`。

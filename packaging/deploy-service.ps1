<#
.SYNOPSIS
  把 Media Relay 便携包部署为 Windows 服务。

.DESCRIPTION
  必须使用管理员 PowerShell 运行。脚本只负责部署程序文件、设置配置目录 ACL、
  注册并启动 MediaRelayService；不会创建快捷方式、安装器或卸载器，也不会自动
  修改防火墙。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\deploy-service.ps1

.EXAMPLE
  .\deploy-service.ps1 -SourceDir D:\packages\MediaRelay-0.3.4-win64
#>
[CmdletBinding()]
param(
  # 含 mediarelay.exe 与 web\dist 的便携包目录；默认是脚本所在目录。
  [string] $SourceDir = $PSScriptRoot,

  # 注册服务后不能移动这个目录。
  [string] $InstallDir = 'C:\Program Files\MediaRelay',

  # 配置、主日志、服务日志和审计日志都放在这里。
  [string] $ConfigDir = 'C:\ProgramData\MediaRelay',

  # 需要登录桌面并运行采集 worker 的账户。默认是当前管理员账户。
  [string] $CaptureUser = '',

  # 只注册服务，不立即启动。
  [switch] $NoStart
)

$ErrorActionPreference = 'Stop'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  throw '请以管理员身份打开 PowerShell，再运行本脚本。'
}
if (-not [Environment]::Is64BitOperatingSystem -or -not [Environment]::Is64BitProcess) {
  throw 'Media Relay 需要 64 位 Windows 和 64 位 PowerShell。'
}
if ([string]::IsNullOrWhiteSpace($CaptureUser)) {
  $CaptureUser = $identity.Name
}

function Get-LocalDirectoryPath {
  param([string] $Value, [string] $Name)
  if ([string]::IsNullOrWhiteSpace($Value)) { throw "$Name 不能为空。" }
  $full = [IO.Path]::GetFullPath($Value)
  if ($full -notmatch '^[A-Za-z]:\\') {
    throw "$Name 必须是本机绝对路径：$full"
  }
  $root = [IO.Path]::GetPathRoot($full)
  if ($full.TrimEnd('\').Equals($root.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase)) {
    throw "$Name 不能指向磁盘根目录：$full"
  }
  return $full.TrimEnd('\')
}

$source = Get-LocalDirectoryPath $SourceDir 'SourceDir'
$install = Get-LocalDirectoryPath $InstallDir 'InstallDir'
$config = Get-LocalDirectoryPath $ConfigDir 'ConfigDir'
$configFile = Join-Path $config 'config.json'
$exe = Join-Path $install 'mediarelay.exe'

$sourceExe = Join-Path $source 'mediarelay.exe'
$sourceWeb = Join-Path $source 'web\dist\index.html'
if (-not (Test-Path -LiteralPath $sourceExe -PathType Leaf)) {
  throw "SourceDir 里找不到 mediarelay.exe：$source"
}
if (-not (Test-Path -LiteralPath $sourceWeb -PathType Leaf)) {
  throw "SourceDir 里找不到 web\dist\index.html：$source"
}
if ($install.StartsWith($source + '\', [StringComparison]::OrdinalIgnoreCase)) {
  throw 'InstallDir 不能位于 SourceDir 内，否则复制源文件时会递归。'
}

$sourceVi = (Get-Item -LiteralPath $sourceExe).VersionInfo
if ($sourceVi.ProductName -ne 'Media Relay' -or
    $sourceVi.FileDescription -ne 'Media Streaming Service') {
  throw "源程序不是预期的 Media Relay 构建：$sourceExe"
}

try {
  $account = New-Object Security.Principal.NTAccount($CaptureUser)
  $captureSid = $account.Translate([Security.Principal.SecurityIdentifier]).Value
} catch {
  throw "无法解析 CaptureUser '$CaptureUser'。请使用 DOMAIN\User 或 MachineName\User。"
}

Write-Host ''
Write-Host '=== Media Relay 服务部署 ===' -ForegroundColor Cyan
Write-Host "  源目录    $source"
Write-Host "  安装目录  $install"
Write-Host "  配置目录  $config"
Write-Host "  桌面账户  $CaptureUser"

$serviceInfo = Get-CimInstance Win32_Service -Filter "Name='MediaRelayService'" -ErrorAction SilentlyContinue
if ($serviceInfo) {
  $registeredPath = [string]$serviceInfo.PathName
  if ($registeredPath.IndexOf($exe, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
    throw ("MediaRelayService 已注册到其他位置：$registeredPath`n" +
           "请先在该位置执行 mediarelay.exe --service uninstall，再重新运行本脚本。")
  }

  Write-Host '  检测到已有服务，先停止以便替换文件...'
  $svc = Get-Service -Name MediaRelayService
  if ($svc.Status -ne 'Stopped') {
    Stop-Service -Name MediaRelayService -Force
    $svc.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
  }

  $deadline = [DateTime]::UtcNow.AddSeconds(40)
  do {
    $blocking = @(Get-Process -Name 'mediarelay' -ErrorAction SilentlyContinue | Where-Object {
      try {
        $_.Path -and
          [IO.Path]::GetFullPath($_.Path).Equals($exe, [StringComparison]::OrdinalIgnoreCase)
      } catch {
        $false
      }
    })
    if ($blocking.Count -eq 0) { break }
    Start-Sleep -Milliseconds 500
  } while ([DateTime]::UtcNow -lt $deadline)

  if ($blocking.Count -ne 0) {
    throw "服务已停止，但仍有 $($blocking.Count) 个 mediarelay 进程占用 $exe。请等候采集线程收尾后重试。"
  }
}

if (-not $source.Equals($install, [StringComparison]::OrdinalIgnoreCase)) {
  New-Item -ItemType Directory -Path $install -Force | Out-Null
  Get-ChildItem -LiteralPath $source -Force | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $install -Recurse -Force
  }
  Write-Host '  已复制便携包到安装目录。'
} else {
  Write-Host '  源目录就是安装目录，跳过文件复制。'
}

if (-not (Test-Path -LiteralPath $exe -PathType Leaf) -or
    -not (Test-Path -LiteralPath (Join-Path $install 'web\dist\index.html') -PathType Leaf)) {
  throw "复制后安装目录不完整：$install"
}

# 先清除旧自定义 ACL，再关闭目录继承，只保留服务账户、管理员和指定桌面账户。
# 最后重置每个子项，让已有 config.json 和审计日志继承这一份 ACL。
New-Item -ItemType Directory -Path $config -Force | Out-Null
function Invoke-Icacls {
  param([string[]] $Arguments)
  & icacls.exe @Arguments | Out-Null
  if ($LASTEXITCODE -ne 0) {
    throw "icacls 失败，退出码 $LASTEXITCODE：icacls $($Arguments -join ' ')"
  }
}
Invoke-Icacls -Arguments @($config, '/reset', '/T', '/C')
Invoke-Icacls -Arguments @($config, '/inheritance:r')
Invoke-Icacls -Arguments @($config, '/grant:r', '*S-1-5-18:(OI)(CI)F')
Invoke-Icacls -Arguments @($config, '/grant:r', '*S-1-5-32-544:(OI)(CI)F')
Invoke-Icacls -Arguments @($config, '/grant:r', "*${captureSid}:(OI)(CI)M")
Get-ChildItem -LiteralPath $config -Force | ForEach-Object {
  Invoke-Icacls -Arguments @($_.FullName, '/reset', '/T', '/C')
}
Write-Host "  配置目录权限已设置（桌面账户 SID $captureSid）。"

$installArgs = @('--service', 'install', '--config', $configFile)
if (-not $NoStart) { $installArgs += '--start' }

Push-Location -LiteralPath $install
try {
  & $exe @installArgs
  if ($LASTEXITCODE -ne 0) {
    throw "服务注册命令失败，退出码 $LASTEXITCODE。"
  }
} finally {
  Pop-Location
}

$registered = Get-CimInstance Win32_Service -Filter "Name='MediaRelayService'"
if (-not $registered -or $registered.DisplayName -ne 'Media Relay Service') {
  throw '服务注册后校验失败：名称或显示名不符合预期。'
}

if (-not $NoStart) {
  $svc = Get-Service -Name MediaRelayService
  if ($svc.Status -ne 'Running') { $svc.WaitForStatus('Running', [TimeSpan]::FromSeconds(30)) }
}

Write-Host ''
Write-Host '部署完成。' -ForegroundColor Green
Write-Host "  服务      $($registered.Name) / $($registered.DisplayName)"
Write-Host "  描述      $($registered.Description)"
Write-Host "  启动类型  $($registered.StartMode)"
Write-Host "  当前状态  $((Get-Service -Name MediaRelayService).Status)"
Write-Host "  配置文件  $configFile"
if (-not (Test-Path -LiteralPath $configFile -PathType Leaf)) {
  Write-Host ''
  Write-Host '首次部署提醒：' -ForegroundColor Yellow
  Write-Host '  1. 立即打开 http://127.0.0.1:8080/ 修改公开的 admin/admin 口令。'
  Write-Host '  2. 改好口令前不要运行防火墙放行命令。'
}
Write-Host ''
Write-Host '修改口令后，按需放行 NVR 访问：'
Write-Host ("  & '{0}' --config '{1}' --firewall add --rtsp --http" -f $exe, $configFile)
Write-Host '管理服务：'
Write-Host ("  & '{0}' --service status" -f $exe)
Write-Host ''

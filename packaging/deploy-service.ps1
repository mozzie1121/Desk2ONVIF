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

  # 写进 Web 与 ONVIF 的管理用户名。密码通过安全输入框读取，不放在命令行里。
  [string] $AdminUser = 'admin',
  [Security.SecureString] $AdminPassword,

  # 新配置或缺少对应字段时使用；已有配置中的自定义值保持不变。
  [string] $HttpHost = '0.0.0.0',
  [ValidateRange(1, 65535)]
  [int] $RtspPort = 554,
  [ValidateRange(1, 65535)]
  [int] $HttpPort = 8080,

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

function ConvertFrom-SecureStringPlainText {
  param([Security.SecureString] $Value)
  $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Value)
  try {
    return [Runtime.InteropServices.Marshal]::PtrToStringUni($bstr)
  } finally {
    [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
  }
}

function Read-ValidatedPassword {
  param([Security.SecureString] $Supplied)
  if ($null -ne $Supplied) {
    $plain = ConvertFrom-SecureStringPlainText $Supplied
  } elseif ([Console]::IsInputRedirected) {
    throw '当前不是交互终端。请用 SecureString 传入 -AdminPassword，例如先 Read-Host -AsSecureString。'
  } else {
    do {
      $first = Read-Host '为 Web 与 ONVIF 设置管理口令（至少 8 位，不回显）' -AsSecureString
      $second = Read-Host '再次输入管理口令' -AsSecureString
      $plain = ConvertFrom-SecureStringPlainText $first
      $plain2 = ConvertFrom-SecureStringPlainText $second
      if ($plain -cne $plain2) { Write-Host '两次输入不一致，请重试。' -ForegroundColor Yellow }
    } while ($plain -cne $plain2)
  }
  if ([string]::IsNullOrWhiteSpace($plain) -or $plain.Length -lt 8 -or $plain -eq 'admin') {
    throw '管理口令至少 8 位，且不能使用出厂值 admin。'
  }
  return $plain
}

function Get-Or-Add-ConfigObject {
  param([object] $Parent, [string] $Name)
  $prop = $Parent.PSObject.Properties[$Name]
  if ($null -eq $prop -or $null -eq $prop.Value) {
    $child = [pscustomobject]@{}
    if ($null -eq $prop) {
      $Parent | Add-Member -NotePropertyName $Name -NotePropertyValue $child
    } else {
      $prop.Value = $child
    }
    return $child
  }
  if ($prop.Value.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') {
    throw "配置字段 $Name 不是 JSON 对象。"
  }
  return $prop.Value
}

function Set-ConfigValue {
  param([object] $Object, [string] $Name, [object] $Value)
  if ($Object.PSObject.Properties.Name -contains $Name) {
    $Object.$Name = $Value
  } else {
    $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
  }
}

function Get-Optional-ConfigValue {
  param([object] $Object, [string] $Name)
  $prop = $Object.PSObject.Properties[$Name]
  if ($null -eq $prop) { return $null }
  return $prop.Value
}

$hostIp = $null
if (-not [Net.IPAddress]::TryParse($HttpHost, [ref]$hostIp) -or
    $hostIp.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
  throw "HttpHost 必须是 IPv4 地址或 0.0.0.0：$HttpHost"
}
if ($RtspPort -eq $HttpPort) {
  throw "RTSP 端口和 HTTP 端口不能相同：$RtspPort"
}
if ([string]::IsNullOrWhiteSpace($AdminUser)) {
  throw 'AdminUser 不能为空。'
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

# 原 Inno 安装器会显式写一份 Web + RTSP + ONVIF 全开的配置。无安装器部署必须
# 在启动前补齐同一件事，不能依赖“配置文件碰巧不存在”的出厂分支，也不能保留一份
# 只开 Web 的旧配置。已有配置先备份，再只修改服务开关、缺失字段和显式传入的值。
$configExists = Test-Path -LiteralPath $configFile -PathType Leaf
$configChanged = $false
if ($configExists) {
  try {
    $configObject = Get-Content -LiteralPath $configFile -Raw -Encoding UTF8 | ConvertFrom-Json
  } catch {
    throw "已有配置文件无法解析，未作修改：$configFile`n$($_.Exception.Message)"
  }
  if ($null -eq $configObject -or
      $configObject.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') {
    throw "已有配置文件的根不是 JSON 对象：$configFile"
  }
} else {
  $configObject = [pscustomobject]@{}
}

$rtspConfig = Get-Or-Add-ConfigObject $configObject 'rtsp'
$webConfig = Get-Or-Add-ConfigObject $configObject 'web'
$onvifConfig = Get-Or-Add-ConfigObject $configObject 'onvif'

foreach ($entry in @(
    @{ Object = $rtspConfig; Name = 'rtsp.enabled' },
    @{ Object = $webConfig; Name = 'web.enabled' },
    @{ Object = $onvifConfig; Name = 'onvif.enabled' })) {
  if ((Get-Optional-ConfigValue $entry.Object 'enabled') -ne $true) {
    Set-ConfigValue $entry.Object 'enabled' $true
    $configChanged = $true
  }
}

function Resolve-ConfigPort {
  param([object] $Object, [string] $Name, [int] $DefaultValue, [bool] $Explicit)
  $raw = Get-Optional-ConfigValue $Object $Name
  if ($Explicit -or $null -eq $raw) { return $DefaultValue }
  $parsed = 0
  if (-not [int]::TryParse([string]$raw, [ref]$parsed) -or $parsed -lt 1 -or $parsed -gt 65535) {
    throw "已有配置字段 $Name 不是有效端口：$raw"
  }
  return $parsed
}
$effectiveRtspPort = Resolve-ConfigPort $rtspConfig 'port' $RtspPort `
  $PSBoundParameters.ContainsKey('RtspPort')
$effectiveHttpPort = Resolve-ConfigPort $webConfig 'port' $HttpPort `
  $PSBoundParameters.ContainsKey('HttpPort')
if ($effectiveRtspPort -eq $effectiveHttpPort) {
  throw "有效配置里的 RTSP 与 HTTP 端口相同：$effectiveRtspPort"
}
if ((Get-Optional-ConfigValue $rtspConfig 'port') -ne $effectiveRtspPort) {
  Set-ConfigValue $rtspConfig 'port' $effectiveRtspPort
  $configChanged = $true
}
if ((Get-Optional-ConfigValue $webConfig 'port') -ne $effectiveHttpPort) {
  Set-ConfigValue $webConfig 'port' $effectiveHttpPort
  $configChanged = $true
}

$effectiveHttpHost = [string](Get-Optional-ConfigValue $webConfig 'host')
if ($PSBoundParameters.ContainsKey('HttpHost') -or
    [string]::IsNullOrWhiteSpace($effectiveHttpHost)) {
  $effectiveHttpHost = $HttpHost
}
$effectiveHostIp = $null
if (-not [Net.IPAddress]::TryParse($effectiveHttpHost, [ref]$effectiveHostIp) -or
    $effectiveHostIp.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
  throw "有效配置里的 web.host 不是 IPv4 地址：$effectiveHttpHost"
}
if ((Get-Optional-ConfigValue $webConfig 'host') -ne $effectiveHttpHost) {
  Set-ConfigValue $webConfig 'host' $effectiveHttpHost
  $configChanged = $true
}

foreach ($name in @('path', 'sub_path')) {
  if ($null -eq (Get-Optional-ConfigValue $rtspConfig $name)) {
    Set-ConfigValue $rtspConfig $name $(if ($name -eq 'path') { '/live' } else { '/live_sub' })
    $configChanged = $true
  }
}
if ($null -eq (Get-Optional-ConfigValue $rtspConfig 'sub_enabled')) {
  Set-ConfigValue $rtspConfig 'sub_enabled' $true
  $configChanged = $true
}
if ((Get-Optional-ConfigValue $rtspConfig 'auth_enabled') -ne $true) {
  Set-ConfigValue $rtspConfig 'auth_enabled' $true
  $configChanged = $true
}
if ((Get-Optional-ConfigValue $webConfig 'auth_enabled') -ne $true) {
  Set-ConfigValue $webConfig 'auth_enabled' $true
  $configChanged = $true
}

$webPassword = [string](Get-Optional-ConfigValue $webConfig 'password')
$onvifPassword = [string](Get-Optional-ConfigValue $onvifConfig 'password')
$needsSafePassword = (-not $configExists) -or
  [string]::IsNullOrWhiteSpace($webPassword) -or $webPassword -eq 'admin' -or
  [string]::IsNullOrWhiteSpace($onvifPassword) -or $onvifPassword -eq 'admin'
if ($null -ne $AdminPassword) {
  $safePassword = Read-ValidatedPassword $AdminPassword
  $setPassword = $true
} elseif ($needsSafePassword) {
  $safePassword = Read-ValidatedPassword $null
  $setPassword = $true
} else {
  $safePassword = $null
  $setPassword = $false
}

if ($setPassword) {
  Set-ConfigValue $webConfig 'password' $safePassword
  Set-ConfigValue $onvifConfig 'password' $safePassword
  $configChanged = $true
}
if (-not $configExists -or $PSBoundParameters.ContainsKey('AdminUser')) {
  if ((Get-Optional-ConfigValue $webConfig 'user') -ne $AdminUser) {
    Set-ConfigValue $webConfig 'user' $AdminUser
    $configChanged = $true
  }
  if ((Get-Optional-ConfigValue $onvifConfig 'user') -ne $AdminUser) {
    Set-ConfigValue $onvifConfig 'user' $AdminUser
    $configChanged = $true
  }
}
$effectiveAdminUser = [string](Get-Optional-ConfigValue $webConfig 'user')
if ([string]::IsNullOrWhiteSpace($effectiveAdminUser)) {
  Set-ConfigValue $webConfig 'user' $AdminUser
  $configChanged = $true
  $effectiveAdminUser = $AdminUser
}
if ([string]::IsNullOrWhiteSpace([string](Get-Optional-ConfigValue $onvifConfig 'user'))) {
  Set-ConfigValue $onvifConfig 'user' $effectiveAdminUser
  $configChanged = $true
}

if ($null -eq (Get-Optional-ConfigValue $onvifConfig 'manufacturer')) {
  Set-ConfigValue $onvifConfig 'manufacturer' 'Media Relay'
  $configChanged = $true
}
if ($null -eq (Get-Optional-ConfigValue $onvifConfig 'model')) {
  Set-ConfigValue $onvifConfig 'model' 'Media Relay'
  $configChanged = $true
}
if ($null -eq (Get-Optional-ConfigValue $onvifConfig 'device_name')) {
  Set-ConfigValue $onvifConfig 'device_name' 'Media Relay'
  $configChanged = $true
}

if ($configChanged) {
  if ($configExists) {
    Copy-Item -LiteralPath $configFile -Destination ($configFile + '.bak-deploy') -Force
  }
  $json = $configObject | ConvertTo-Json -Depth 100
  [IO.File]::WriteAllText(
    $configFile,
    ($json + [Environment]::NewLine),
    (New-Object Text.UTF8Encoding($false)))
  Write-Host "  已写入完整配置（Web / RTSP / ONVIF 均启用）：$configFile"
} else {
  Write-Host "  已有配置已启用 Web / RTSP / ONVIF，保持不变：$configFile"
}
$webPassword = $null
$onvifPassword = $null
$safePassword = $null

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

function Test-LocalTcpPort {
  param([string] $HostName, [int] $Port)
  $client = New-Object Net.Sockets.TcpClient
  try {
    $iar = $client.BeginConnect($HostName, $Port, $null, $null)
    if (-not $iar.AsyncWaitHandle.WaitOne(1000)) { return $false }
    $client.EndConnect($iar)
    return $true
  } catch {
    return $false
  } finally {
    $client.Close()
  }
}

function Invoke-RtspOptionsProbe {
  param([string] $HostName, [int] $Port, [string] $Path)
  $client = New-Object Net.Sockets.TcpClient
  try {
    $client.Connect($HostName, $Port)
    $client.ReceiveTimeout = 5000
    $client.SendTimeout = 5000
    $stream = $client.GetStream()
    $request = "OPTIONS rtsp://${HostName}:$Port$Path RTSP/1.0`r`nCSeq: 1`r`n`r`n"
    $bytes = [Text.Encoding]::ASCII.GetBytes($request)
    $stream.Write($bytes, 0, $bytes.Length)
    $buffer = New-Object byte[] 1024
    $count = $stream.Read($buffer, 0, $buffer.Length)
    if ($count -le 0) { throw 'RTSP 端口接受连接后没有返回数据。' }
    $reply = [Text.Encoding]::ASCII.GetString($buffer, 0, $count)
    if (-not $reply.StartsWith('RTSP/1.0 ')) {
      throw "RTSP 返回了非 RTSP 响应：$($reply.Substring(0, [Math]::Min(80, $reply.Length)))"
    }
  } finally {
    $client.Close()
  }
}

if (-not $NoStart) {
  $probeHost = if ($effectiveHttpHost -eq '0.0.0.0') { '127.0.0.1' } else { $effectiveHttpHost }
  $deadline = [DateTime]::UtcNow.AddSeconds(60)
  do {
    $rtspReady = Test-LocalTcpPort '127.0.0.1' $effectiveRtspPort
    $httpReady = Test-LocalTcpPort $probeHost $effectiveHttpPort
    if ($rtspReady -and $httpReady) { break }
    Start-Sleep -Milliseconds 500
  } while ([DateTime]::UtcNow -lt $deadline)
  if (-not $rtspReady -or -not $httpReady) {
    throw ("服务进程在运行，但 60 秒内 RTSP $effectiveRtspPort / HTTP $effectiveHttpPort 没有全部就绪。" +
           "请确认桌面账户已登录，并查看配置目录里的 service.log 与 mediarelay.log。")
  }

  try {
    $web = Invoke-WebRequest -UseBasicParsing -Uri "http://${probeHost}:$effectiveHttpPort/" -TimeoutSec 10
    if ($web.StatusCode -ne 200) { throw "Web 首页 HTTP $($web.StatusCode)。" }
  } catch {
    throw "Web 端口已监听，但首页请求失败：$($_.Exception.Message)"
  }

  $soap = @'
<?xml version="1.0" encoding="UTF-8"?>
<soap:Envelope xmlns:soap="http://www.w3.org/2003/05/soap-envelope"
               xmlns:tds="http://www.onvif.org/ver10/device/wsdl">
  <soap:Body><tds:GetSystemDateAndTime/></soap:Body>
</soap:Envelope>
'@
  try {
    $onvif = Invoke-WebRequest -UseBasicParsing -Method Post `
      -Uri "http://${probeHost}:$effectiveHttpPort/onvif/device_service" `
      -ContentType 'application/soap+xml; charset=utf-8' `
      -Body ([Text.Encoding]::UTF8.GetBytes($soap)) -TimeoutSec 10
    if ($onvif.StatusCode -ne 200 -or [string]$onvif.Content -notmatch 'GetSystemDateAndTimeResponse') {
      throw 'ONVIF device_service 没有返回 GetSystemDateAndTimeResponse。'
    }
  } catch {
    throw "ONVIF 探测失败：$($_.Exception.Message)"
  }

  try {
    Invoke-RtspOptionsProbe '127.0.0.1' $effectiveRtspPort ([string](Get-Optional-ConfigValue $rtspConfig 'path'))
  } catch {
    throw "RTSP 探测失败：$($_.Exception.Message)"
  }
}

Write-Host ''
Write-Host '部署完成。' -ForegroundColor Green
Write-Host "  服务      $($registered.Name) / $($registered.DisplayName)"
Write-Host "  描述      $($registered.Description)"
Write-Host "  启动类型  $($registered.StartMode)"
Write-Host "  当前状态  $((Get-Service -Name MediaRelayService).Status)"
Write-Host "  配置文件  $configFile"
Write-Host "  管理用户  $effectiveAdminUser（口令已在部署时安全录入，不在输出中显示）"
Write-Host "  功能      Web:$effectiveHttpPort  RTSP:$effectiveRtspPort  ONVIF:同一 HTTP 端口"
if (-not $NoStart) {
  Write-Host '  探测      Web 首页、ONVIF GetSystemDateAndTime、RTSP OPTIONS 均已通过'
}
Write-Host ''
Write-Host '按需放行 NVR 访问：'
Write-Host ("  & '{0}' --config '{1}' --firewall add --rtsp --http" -f $exe, $configFile)
Write-Host '管理服务：'
Write-Host ("  & '{0}' --service status" -f $exe)
Write-Host ''

<#
.SYNOPSIS
  构建并生成 Media Relay 便携包。

.DESCRIPTION
  发布物只有一个 zip，不生成安装器、卸载器或快捷方式。服务仍可通过
  mediarelay.exe --service install/remove/status 管理。
#>
[CmdletBinding()]
param(
  [switch] $NoBuild,
  [switch] $NoBump,
  [int] $Jobs = 0
)
$ErrorActionPreference = 'Stop'

$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$bin = Join-Path $root 'build\bin'
$web = Join-Path $root 'web\dist'
$pack = Join-Path $root 'packaging'
$release = Join-Path $root 'release'
$cmakePath = Join-Path $root 'CMakeLists.txt'

Write-Host ''
Write-Host '=== Media Relay release builder ===' -ForegroundColor Cyan
Write-Host ('-' * 60)

if ($NoBuild -and -not $NoBump) {
  throw '-NoBuild 必须与 -NoBump 一起使用，避免包名和 EXE 版本不一致。'
}

$versionRe = [regex]'(?m)^[ \t]*VERSION[ \t]+(\d+)\.(\d+)\.(\d+)[ \t]*$'
if (-not $NoBump) {
  $text = [IO.File]::ReadAllText($cmakePath)
  $vm = $versionRe.Match($text)
  if (-not $vm.Success) { throw 'CMakeLists.txt 里没有 VERSION x.y.z。' }
  $oldVer = '{0}.{1}.{2}' -f $vm.Groups[1].Value, $vm.Groups[2].Value, $vm.Groups[3].Value
  $newVer = '{0}.{1}.{2}' -f $vm.Groups[1].Value, $vm.Groups[2].Value, ([int]$vm.Groups[3].Value + 1)
  $bumped = $text.Remove($vm.Index, $vm.Length).Insert($vm.Index, "  VERSION $newVer")
  [IO.File]::WriteAllText($cmakePath, $bumped, (New-Object Text.UTF8Encoding $false))
  Write-Host "  版本自增          $oldVer -> $newVer"
} else {
  Write-Host '  版本自增          跳过（-NoBump）'
}

$m = $versionRe.Match([IO.File]::ReadAllText($cmakePath))
if (-not $m.Success) { throw 'CMakeLists.txt 里没有 VERSION x.y.z。' }
$version = '{0}.{1}.{2}' -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value
Write-Host "  版本              $version"

if (-not $NoBuild) {
  Write-Host '  [1/3] 构建后端...'
  $buildArgs = @('-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'build.ps1'))
  if ($Jobs -gt 0) { $buildArgs += @('-Jobs', "$Jobs") }
  & powershell @buildArgs
  if ($LASTEXITCODE -ne 0) { throw "后端构建失败，退出码 $LASTEXITCODE" }

  Write-Host '  [2/3] 构建前端...'
  Push-Location (Join-Path $root 'web')
  try {
    if (-not (Test-Path -LiteralPath 'node_modules')) {
      & npm ci
      if ($LASTEXITCODE -ne 0) { throw 'npm ci 失败' }
    }
    & npm run build
    if ($LASTEXITCODE -ne 0) { throw 'npm run build 失败' }
  } finally {
    Pop-Location
  }
} else {
  Write-Host '  [1/3] 后端            跳过（-NoBuild）'
  Write-Host '  [2/3] 前端            跳过（-NoBuild）'
}

$exe = Join-Path $bin 'mediarelay.exe'
$indexHtml = Join-Path $web 'index.html'
if (-not (Test-Path -LiteralPath $exe)) { throw "找不到 $exe" }
if (-not (Test-Path -LiteralPath $indexHtml)) { throw "找不到 $indexHtml" }

$vi = (Get-Item -LiteralPath $exe).VersionInfo
if ($vi.FileVersion -ne $version) {
  throw "EXE 版本是 $($vi.FileVersion)，CMakeLists.txt 是 $version。"
}
if ($vi.ProductName -ne 'Media Relay') {
  throw "EXE ProductName 应为 Media Relay，实际是 $($vi.ProductName)。"
}
if ($vi.FileDescription -ne 'Media Streaming Service') {
  throw "EXE FileDescription 应为 Media Streaming Service，实际是 $($vi.FileDescription)。"
}
if ($vi.OriginalFilename -ne 'mediarelay.exe') {
  throw "EXE OriginalFilename 应为 mediarelay.exe，实际是 $($vi.OriginalFilename)。"
}
Write-Host "  EXE 元数据        $($vi.FileVersion) / $($vi.ProductName) / $($vi.FileDescription)"

Write-Host '  [3/3] 生成便携包...'
$portableRoot = Join-Path $release 'portable'
$stage = Join-Path $portableRoot "MediaRelay-$version-win64"
if (Test-Path -LiteralPath $portableRoot) {
  Remove-Item -LiteralPath $portableRoot -Recurse -Force
}
$null = New-Item -ItemType Directory -Path $stage -Force
$null = New-Item -ItemType Directory -Path (Join-Path $stage 'web\dist') -Force

Copy-Item -LiteralPath $exe -Destination $stage
Copy-Item -Path (Join-Path $bin '*.dll') -Destination $stage
Copy-Item -Path (Join-Path $web '*') -Destination (Join-Path $stage 'web\dist') -Recurse
foreach ($name in @('LICENSE', 'LICENSE-GPL-3.0.txt')) {
  Copy-Item -LiteralPath (Join-Path $root $name) -Destination $stage
}
Copy-Item -LiteralPath (Join-Path $pack 'THIRD-PARTY.md') -Destination $stage
Copy-Item -LiteralPath (Join-Path $pack 'README-release.md') -Destination (Join-Path $stage 'README.md')
Copy-Item -LiteralPath (Join-Path $root 'resources\mediarelay.ico') -Destination $stage
Copy-Item -Path (Join-Path $pack '*.bat') -Destination $stage
Copy-Item -Path (Join-Path $pack '*.ps1') -Destination $stage

# Windows PowerShell 5.1 依靠 BOM 识别含中文的 UTF-8 脚本；.bat 则绝不能带 BOM。
foreach ($f in Get-ChildItem -LiteralPath $stage -Filter *.ps1) {
  $bytes = [IO.File]::ReadAllBytes($f.FullName)
  if (-not ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)) {
    [IO.File]::WriteAllBytes($f.FullName, ([byte[]](0xEF, 0xBB, 0xBF) + $bytes))
  }
}
foreach ($f in Get-ChildItem -LiteralPath $stage -Filter *.bat) {
  $bytes = [IO.File]::ReadAllBytes($f.FullName)
  if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
    [IO.File]::WriteAllBytes($f.FullName, $bytes[3..($bytes.Length - 1)])
  }
  if ([IO.File]::ReadAllBytes($f.FullName) | Where-Object { $_ -gt 127 }) {
    throw "$($f.Name) 含非 ASCII 字节。"
  }
}

$forbidden = Get-ChildItem -LiteralPath $stage -Recurse -File | Where-Object {
  $_.Name -match '^(unins\d*\.exe|.*Setup.*\.exe|.*\.lnk|.*\.url)$'
}
if ($forbidden) {
  throw "便携包中出现安装/卸载或快捷方式文件：$($forbidden.Name -join ', ')"
}

$zipPath = Join-Path $release "MediaRelay-$version-win64.zip"
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
Compress-Archive -Path $stage -DestinationPath $zipPath -CompressionLevel Optimal

$setupArtifacts = @(Get-ChildItem -LiteralPath $release -File -ErrorAction SilentlyContinue | Where-Object {
  $_.Name -match 'Setup.*\.exe$'
})
if ($setupArtifacts) {
  throw "release 目录中出现了安装器：$($setupArtifacts.Name -join ', ')"
}

Write-Host ''
Write-Host ("  完成：{0}  ({1:N1} MB)" -f $zipPath, ((Get-Item -LiteralPath $zipPath).Length / 1MB)) -ForegroundColor Green
Write-Host '  服务管理：mediarelay.exe --service install/uninstall/status'
Write-Host ''

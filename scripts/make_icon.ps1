<#
  生成 resources\mediarelay.ico（以及作为参考的 icon.png）。

  图形是**用 GDI+ 画出来的**，不是一张需要人来维护的二进制素材 —— 这样它能进
  版本库、能改、能一眼看出画的是什么。设计上有意只用大色块：
  16x16 的任务栏图标放不下任何细节，细线和小字在那个尺寸下会糊成一团。
  图形只用深色圆角底和三个相连的节点，不含显示器、镜头或录制标记。

  用法：powershell -ExecutionPolicy Bypass -File scripts\make_icon.ps1
#>
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$res  = Join-Path $root 'resources'
$null = New-Item -ItemType Directory -Path $res -Force
$png  = Join-Path $res 'icon.png'
$ico  = Join-Path $res 'mediarelay.ico'

# --- 先画一张 1024 的大图，缩小的活交给 ICO 生成那一步 ----------------------
$S = 1024
$bmp = New-Object System.Drawing.Bitmap($S, $S, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g.Clear([System.Drawing.Color]::Transparent)

function New-RoundedPath([single]$x, [single]$y, [single]$w, [single]$h, [single]$r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc($x, $y, $d, $d, 180, 90)
    $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90)
    $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    return $p
}

# 底色：中性石墨灰渐变
$bgRect = New-Object System.Drawing.Rectangle(0, 0, $S, $S)
$bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
        $bgRect,
        [System.Drawing.Color]::FromArgb(255, 59, 70, 82),
        [System.Drawing.Color]::FromArgb(255, 22, 27, 33),
        [System.Drawing.Drawing2D.LinearGradientMode]::ForwardDiagonal)
$path = New-RoundedPath 0 0 $S $S 190
$g.FillPath($bg, $path)

# 一条水平中继路径连接三个节点。色块足够粗，缩到 16px 仍能读出拓扑。
$lineColor = [System.Drawing.Color]::FromArgb(255, 220, 228, 234)
$linePen = New-Object System.Drawing.Pen($lineColor, 70)
$linePen.StartCap = [System.Drawing.Drawing2D.LineCap]::Round
$linePen.EndCap   = [System.Drawing.Drawing2D.LineCap]::Round
$g.DrawLine($linePen, 250, 512, 774, 512)

$node = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 238, 243, 247))
$center = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 126, 174, 171))
$g.FillEllipse($node,   126, 388, 248, 248)
$g.FillEllipse($center, 408, 408, 208, 208)
$g.FillEllipse($node,   650, 388, 248, 248)
$linePen.Dispose()
$node.Dispose()
$center.Dispose()

$g.Dispose()
$bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png)

# --- PNG → 多尺寸 ICO -------------------------------------------------------
# 每个尺寸单独存一条 32bpp BMP-DIB（XOR 位图倒序 BGRA + 全零 AND 掩码）。
# 32bpp 下透明度由 alpha 通道带，AND 掩码必须留着且全零。
$sizes = @(256, 128, 64, 48, 32, 16)
$blobs = New-Object System.Collections.Generic.List[byte[]]
$img = [System.Drawing.Image]::FromFile($png)

foreach ($s in $sizes) {
    $sb = New-Object System.Drawing.Bitmap($s, $s, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $sg = [System.Drawing.Graphics]::FromImage($sb)
    $sg.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $sg.PixelOffsetMode   = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $sg.CompositingMode   = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
    $sg.DrawImage($img, 0, 0, $s, $s)
    $sg.Dispose()

    $rect = New-Object System.Drawing.Rectangle(0, 0, $s, $s)
    $data = $sb.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::ReadOnly,
                         [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $stride = [Math]::Abs($data.Stride)
    $raw = New-Object byte[] ($stride * $s)
    [System.Runtime.InteropServices.Marshal]::Copy($data.Scan0, $raw, 0, $raw.Length)
    $sb.UnlockBits($data)

    $xor = New-Object byte[] ($s * $s * 4)
    for ($y = 0; $y -lt $s; $y++) {
        [Array]::Copy($raw, $y * $stride, $xor, ($s - 1 - $y) * ($s * 4), $s * 4)
    }
    $andRowPadded = [Math]::Ceiling([Math]::Ceiling($s / 8.0) / 4.0) * 4
    $and = New-Object byte[] ($andRowPadded * $s)

    $ms = New-Object System.IO.MemoryStream
    $bw = New-Object System.IO.BinaryWriter($ms)
    $bw.Write([int32]40); $bw.Write([int32]$s); $bw.Write([int32]($s * 2))
    $bw.Write([int16]1); $bw.Write([int16]32); $bw.Write([int32]0)
    $bw.Write([int32]($xor.Length + $and.Length))
    $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([int32]0); $bw.Write([int32]0)
    $bw.Write($xor); $bw.Write($and); $bw.Flush()
    $blobs.Add($ms.ToArray())
    $bw.Dispose(); $ms.Dispose(); $sb.Dispose()
}
$img.Dispose()
$bmp.Dispose()

$offset = 6 + 16 * $sizes.Count
$out = New-Object System.IO.MemoryStream
$w = New-Object System.IO.BinaryWriter($out)
$w.Write([int16]0); $w.Write([int16]1); $w.Write([int16]$sizes.Count)
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $s = $sizes[$i]; $dim = if ($s -ge 256) { 0 } else { $s }
    $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([int16]1); $w.Write([int16]32)
    $w.Write([int32]$blobs[$i].Length); $w.Write([int32]$offset)
    $offset += $blobs[$i].Length
}
foreach ($b in $blobs) { $w.Write($b) }
$w.Flush()
[IO.File]::WriteAllBytes($ico, $out.ToArray())
$w.Dispose(); $out.Dispose()

Write-Host ("wrote {0}  ({1} bytes, {2} sizes: {3})" -f `
    $ico, (Get-Item $ico).Length, $sizes.Count, ($sizes -join '/'))
Write-Host ("      {0} (source art, for reference)" -f $png)

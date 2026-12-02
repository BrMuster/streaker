param([string]$OutIco, [string]$OutPng)
Add-Type -AssemblyName System.Drawing

function New-Path([single[]]$pts) {
    # pts: start x,y then groups of 6 (bezier control1, control2, end)
    $p = New-Object Drawing.Drawing2D.GraphicsPath
    $x = $pts[0]; $y = $pts[1]
    for ($i = 2; $i -lt $pts.Count; $i += 6) {
        $p.AddBezier($x, $y, $pts[$i], $pts[$i+1], $pts[$i+2], $pts[$i+3], $pts[$i+4], $pts[$i+5])
        $x = $pts[$i+4]; $y = $pts[$i+5]
    }
    $p.CloseFigure()
    return $p
}

function Draw-Fire([int]$size) {
    $bmp = New-Object Drawing.Bitmap($size, $size, [Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = 'AntiAlias'
    $g.Clear([Drawing.Color]::Transparent)
    $s = $size / 256.0
    $g.ScaleTransform($s, $s)

    $outer = New-Path @(128,248, 66,248, 30,205, 36,152, 40,112, 66,92, 76,54, 96,80, 102,98, 106,112, 110,72, 128,36, 156,6, 166,50, 196,74, 210,110, 220,134, 226,152, 222,172, 216,216, 184,248, 128,248)
    $b1 = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.Point(0, 0)), (New-Object Drawing.Point(0, 256)),
        [Drawing.Color]::FromArgb(255, 255, 140, 20), [Drawing.Color]::FromArgb(255, 220, 38, 20))
    $g.FillPath($b1, $outer)

    $inner = New-Path @(128,240, 90,240, 72,212, 80,180, 86,152, 108,138, 118,104, 134,134, 160,148, 172,180, 182,214, 162,240, 128,240)
    $b2 = New-Object Drawing.Drawing2D.LinearGradientBrush((New-Object Drawing.Point(0, 100)), (New-Object Drawing.Point(0, 240)),
        [Drawing.Color]::FromArgb(255, 255, 228, 70), [Drawing.Color]::FromArgb(255, 255, 160, 10))
    $g.FillPath($b2, $inner)

    $core = New-Path @(128,236, 108,236, 98,220, 104,202, 110,186, 122,178, 128,160, 136,180, 150,190, 154,206, 158,224, 146,236, 128,236)
    $b3 = New-Object Drawing.SolidBrush([Drawing.Color]::FromArgb(255, 255, 248, 200))
    $g.FillPath($b3, $core)

    $g.Dispose()
    return $bmp
}

$sizes = 256, 64, 48, 32, 24, 16
$pngs = foreach ($sz in $sizes) {
    $bmp = Draw-Fire $sz
    $ms = New-Object IO.MemoryStream
    $bmp.Save($ms, [Drawing.Imaging.ImageFormat]::Png)
    if ($sz -eq 256 -and $OutPng) { $bmp.Save($OutPng, [Drawing.Imaging.ImageFormat]::Png) }
    $bmp.Dispose()
    , $ms.ToArray()
}

# .ico file: header, one directory entry per size, then the PNG images
$fs = [IO.File]::Create($OutIco)
$w = New-Object IO.BinaryWriter($fs)
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $sz = $sizes[$i]; $len = $pngs[$i].Length
    $w.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz }))); $w.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz })))
    $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$len); $w.Write([uint32]$offset)
    $offset += $len
}
foreach ($p in $pngs) { $w.Write($p) }
$w.Close()
"Wrote $OutIco"

# Scales an image down so neither side is over -max pixels (never up), and
# saves it as JPEG (quality 90) or PNG (keeps transparency) by -out's extension.
# Used by tools/slim_avatar.js.
param([string]$in, [string]$out, [int]$max = 1024)
Add-Type -AssemblyName System.Drawing
$src = [System.Drawing.Image]::FromFile($in)
$scale = [math]::Min(1.0, $max / [math]::Max($src.Width, $src.Height))
$w = [math]::Max(1, [int][math]::Round($src.Width * $scale))
$h = [math]::Max(1, [int][math]::Round($src.Height * $scale))
$dst = New-Object System.Drawing.Bitmap $w, $h, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$g = [System.Drawing.Graphics]::FromImage($dst)
$g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
$g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
$g.CompositingMode = [System.Drawing.Drawing2D.CompositingMode]::SourceCopy
$attr = New-Object System.Drawing.Imaging.ImageAttributes
$attr.SetWrapMode([System.Drawing.Drawing2D.WrapMode]::TileFlipXY)
$g.DrawImage($src, (New-Object System.Drawing.Rectangle 0, 0, $w, $h), 0, 0, $src.Width, $src.Height, [System.Drawing.GraphicsUnit]::Pixel, $attr)
$g.Dispose()
if ($out -match '\.jpe?g$') {
	$codec = [System.Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object { $_.MimeType -eq "image/jpeg" }
	$ep = New-Object System.Drawing.Imaging.EncoderParameters 1
	$ep.Param[0] = New-Object System.Drawing.Imaging.EncoderParameter ([System.Drawing.Imaging.Encoder]::Quality), ([long]90)
	$dst.Save($out, $codec, $ep)
} else {
	$dst.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
}
"$($src.Width)x$($src.Height) -> ${w}x${h} $((Get-Item $out).Length) bytes"
$src.Dispose()
$dst.Dispose()

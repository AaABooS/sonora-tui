# Windows album artwork. Media and image files are opened read-only.
function Resize-CoverBitmap([Drawing.Image]$image, [int]$size) {
    $bitmap = [Drawing.Bitmap]::new($size, $size, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
    try {
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.Clear([Drawing.Color]::FromArgb(19, 28, 44))
            $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::Half
            $scale = $size / [double][Math]::Max($image.Width, $image.Height)
            $width = [float]($image.Width * $scale)
            $height = [float]($image.Height * $scale)
            $rect = [Drawing.RectangleF]::new(($size - $width) / 2, ($size - $height) / 2, $width, $height)
            $graphics.DrawImage($image, $rect)
        } finally { $graphics.Dispose() }
        return $bitmap
    } catch { $bitmap.Dispose(); throw }
}

function Read-CoverBitmap([string]$trackPath, [int]$size = 64) {
    $tagLibrary = Join-Path $PSScriptRoot 'taglib/lib/netstandard2.0/TagLibSharp.dll'
    try { Add-Type -AssemblyName System.Drawing.Common } catch { return }
    if (Test-Path -LiteralPath $tagLibrary -PathType Leaf) {
        try {
            if (!('TagLib.File' -as [type])) { [void][Reflection.Assembly]::LoadFrom($tagLibrary) }
            $file = [TagLib.File]::Create($trackPath, [TagLib.ReadStyle]::None)
            try {
                $pictures = @($file.Tag.Pictures | Sort-Object { if ($_.Type -eq [TagLib.PictureType]::FrontCover) { 0 } else { 1 } })
                foreach ($picture in $pictures) {
                    if ($picture.Data.Count -le 0 -or $picture.Data.Count -gt 20MB) { continue }
                    $stream = [IO.MemoryStream]::new($picture.Data.Data, $false)
                    try {
                        $image = [Drawing.Image]::FromStream($stream)
                        try { return (Resize-CoverBitmap $image $size) }
                        finally { $image.Dispose() }
                    } catch { } finally { $stream.Dispose() }
                }
            } finally { $file.Dispose() }
        } catch { }
    }
    $folder = [IO.Path]::GetDirectoryName($trackPath)
    $names = [IO.Path]::GetFileNameWithoutExtension($trackPath), 'cover', 'folder', 'front', 'album', 'artwork'
    foreach ($name in $names) {
        foreach ($extension in '.jpg','.jpeg','.png','.bmp','.gif') {
            $path = Join-Path $folder ($name + $extension)
            try {
                $imageFile = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
                if (!$imageFile -or $imageFile.PSIsContainer -or $imageFile.Length -gt 20MB) { continue }
                $stream = [IO.File]::OpenRead($path)
                try {
                    $image = [Drawing.Image]::FromStream($stream)
                    try { return (Resize-CoverBitmap $image $size) }
                    finally { $image.Dispose() }
                } finally { $stream.Dispose() }
            } catch { continue }
        }
    }
}

function Get-CoverSixel([Drawing.Bitmap]$bitmap, [int]$size) {
    if (!('TerminalMusic.SixelEncoder' -as [type])) {
        Add-Type -Path (Join-Path $PSScriptRoot 'SixelEncoder.cs')
    }
    $scaled = Resize-CoverBitmap $bitmap $size
    try {
        $data = $scaled.LockBits([Drawing.Rectangle]::new(0, 0, $size, $size),
            [Drawing.Imaging.ImageLockMode]::ReadOnly, [Drawing.Imaging.PixelFormat]::Format24bppRgb)
        try {
            $stride = [Math]::Abs($data.Stride)
            $bytes = [byte[]]::new($stride * $size)
            for ($row = 0; $row -lt $size; $row++) {
                [Runtime.InteropServices.Marshal]::Copy([IntPtr]::Add($data.Scan0, $row * $data.Stride),
                    $bytes, $row * $stride, $stride)
            }
        } finally { $scaled.UnlockBits($data) }
        return [TerminalMusic.SixelEncoder]::Encode($bytes, $size, $size, $stride)
    } finally { $scaled.Dispose() }
}

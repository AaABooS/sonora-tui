#requires -Version 7.0
param(
    [string]$Root = (Join-Path $env:USERPROFILE 'Music'),
    [switch]$Check,
    [switch]$Preview,
    [switch]$Ascii,
    [ValidateSet('Auto','Sixel','Cells')][string]$CoverRenderer = 'Auto',
    [ValidateSet('Aurora','Ember','Jade','Nord','Dracula','Solarized','Monokai','Ocean','Rose Pine','Amber','Matrix','Graphite')]
    [string]$ThemeName,
    [ValidateRange(44,250)][int]$PreviewWidth = 112,
    [ValidateRange(17,100)][int]$PreviewHeight = 32
)
$ErrorActionPreference = 'Stop'
if (!$Check -and !$Preview -and ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected)) {
    throw 'Open an interactive Windows Terminal tab to run the player.'
}

$root = [IO.Path]::TrimEndingDirectorySeparator((Resolve-Path -LiteralPath $Root).ProviderPath)
$support = Join-Path $PSScriptRoot 'MusicPlayer.Audio'
if (!('TerminalMusic.AudioEngine' -as [type])) {
    $references = @(foreach ($part in 'core', 'winmm', 'wasapi') {
        (Get-ChildItem -LiteralPath (Join-Path $support "$part\lib\netstandard2.0") -Filter 'NAudio*.dll').FullName
    })
    foreach ($assembly in $references) { [void][Reflection.Assembly]::LoadFrom($assembly) }
    Add-Type -Path (Join-Path $support 'AudioEngine.cs') -ReferencedAssemblies ($references + 'System.Runtime.dll' + 'System.Threading.dll' + 'netstandard.dll')
}
if (!('TerminalMusic.LibraryMonitor' -as [type])) {
    Add-Type -Path (Join-Path $support 'LibraryMonitor.cs')
}
. (Join-Path $support 'CoverArt.ps1')
$audio = [TerminalMusic.AudioEngine]::new()
$coverTrack = $null
$coverBitmap = $null
$terminalArt = $null
$nativeCover = $null
$coverSixel = ''
$coverFrame = @()
$coverFrameKey = ''
$libraryMonitor = $null
$defaultStore = Join-Path $PSScriptRoot '.music-player.json'
$defaultRoot = Join-Path $env:USERPROFILE 'Music'
if ($root -ieq $defaultRoot) {
    $store = $defaultStore
} else {
    $scope = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($root.ToUpperInvariant())
    ))
    $store = Join-Path $support "State\$scope.json"
}
$extensions = '.mp3', '.flac', '.wav', '.m4a', '.aac', '.wma', '.ogg', '.opus', '.aiff', '.aif', '.alac'
$tabs = 'Library', 'Folders', 'Favorites', 'Playlists', 'Queue'
$bandNames = '63', '180', '500', '1.4k', '4k', '10k'
$presets = [ordered]@{
    Flat = @(0,0,0,0,0,0)
    Bass = @(6,4,0,-1,0,0)
    Vocal = @(-3,-1,1,4,3,0)
    Bright = @(-1,0,0,1,4,5)
    Night = @(-4,-2,1,2,-1,-3)
    'Cinema' = @(4, 2, -1, 1, 2, 3)
    'Lo-Fi' = @(2, 3, 1, -1, -3, -5)
    'Rock' = @(4, 2, -2, 1, 3, 2)
    'Acoustic' = @(-2, 0, 2, 2, 1, 3)
    'Electronic' = @(5, 2, -2, -1, 2, 4)
    'Jazz' = @(2, 1, 0, 2, 1, 2)
    'Warm' = @(2, 3, 2, 0, -1, -2)
    'Air' = @(-2, -1, 0, 1, 2, 4)
}
$themes = @(
    @{ Name = 'Aurora';    Accent = 117; Secondary = 176; Selection = 24 }
    @{ Name = 'Ember';     Accent = 215; Secondary = 203; Selection = 52 }
    @{ Name = 'Jade';      Accent = 121; Secondary = 80;  Selection = 23 }
    @{ Name = 'Nord';      Accent = 153; Secondary = 109; Selection = 60 }
    @{ Name = 'Dracula';   Accent = 141; Secondary = 212; Selection = 54 }
    @{ Name = 'Solarized'; Accent = 37;  Secondary = 178; Selection = 24 }
    @{ Name = 'Monokai';   Accent = 154; Secondary = 197; Selection = 58 }
    @{ Name = 'Ocean';     Accent = 45;  Secondary = 75;  Selection = 25 }
    @{ Name = 'Rose Pine'; Accent = 217; Secondary = 182; Selection = 95 }
    @{ Name = 'Amber';     Accent = 220; Secondary = 208; Selection = 94 }
    @{ Name = 'Matrix';    Accent = 83;  Secondary = 40;  Selection = 22 }
    @{ Name = 'Graphite';  Accent = 252; Secondary = 246; Selection = 238 }
)
$unicodeGlyphs = @{
    Fill = '━'; Rule = '─'; Spectrum = ' ▁▂▃▄▅▆▇█'; Slider = '────┼────'; Dot = '●'
    Pointer = $glyphs.Pointer; Folder = '▸'; Playing = '▶'; Favorite = '♥'; Paused = 'Ⅱ'; Stopped = '■'
    Bullet = '·'; Divider = '│'; Prompt = '▏'; Truncate = '…'
}
$asciiGlyphs = @{
    Fill = '='; Rule = '-'; Spectrum = ' .,:;ox%#'; Slider = '----+----'; Dot = 'o'
    Pointer = '>'; Folder = '+'; Playing = '>'; Favorite = '*'; Paused = '|'; Stopped = '#'
    Bullet = '.'; Divider = '|'; Prompt = '_'; Truncate = '~'
}
$vt = [char]27
$tracks = @()
$byPath = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
$stars = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$playlists = @{}
$imported = @{}
$queue = [Collections.Generic.List[object]]::new()
$mediaTags = @{}
$shell = $null
$volume = 65
$muted = $false
$repeat = 'Off'
$shuffle = $false
$sort = 'Folder'
$theme = 0
$asciiMode = [bool]$Ascii
$glyphs = if ($asciiMode) { $asciiGlyphs } else { $unicodeGlyphs }
$themeMenu = $false
$themeBeforeMenu = 0
$helpOffset = 0
$visualNames = @('FREQUENCY SPECTRUM','STEREO LEVEL','OFF','MIRROR','SKYLINE','LED MATRIX','BASS VORTEX','WATERFALL','STUDIO')
$trail = [Collections.Generic.List[string]]::new()
$crest = [double[]]::new(0)
$visual = 0
[float[]]$eq = $presets.Flat
$eqName = 'Flat'
$band = 0
$eqOpen = $false
$showHelp = $false
$source = 'Library'
$collection = ''
$query = ''
$cursor = 0
$pageRows = 10
$view = @()
$index = -1
$resume = $null
$status = ''
$prompt = ''
$promptText = ''
$spectrum = [float[]]::new(28)

function Read-Playlist([string]$file) {
    $parent = Split-Path -LiteralPath $file
    foreach ($line in [IO.File]::ReadLines($file)) {
        $path = $line.Trim()
        if (!$path -or $path.StartsWith('#')) { continue }
        try {
            if ($path -match '^file:') { $path = ([uri]$path).LocalPath }
            if ($path -match '^[a-z][a-z0-9+.-]*://') { continue }
            $path = [IO.Path]::GetFullPath($path, $parent)
            if ($byPath.ContainsKey($path)) { $byPath[$path].Path }
        } catch { continue }
    }
}

function Read-Library {
    $byPath.Clear()
    $files = @(Get-ChildItem -LiteralPath $root -File -Recurse -ErrorAction SilentlyContinue)
    $script:tracks = @($files | Where-Object Extension -In $extensions | Sort-Object FullName | ForEach-Object {
        $relative = [IO.Path]::GetRelativePath($root, $_.FullName)
        $folder = [IO.Path]::GetDirectoryName($relative)
        if (!$folder) { $folder = '(Music root)' }
        $track = [pscustomobject]@{ Path = $_.FullName; Relative = $relative; Name = $_.BaseName; Folder = $folder }
        $byPath[$track.Path] = $track
        $track
    })
    $imported.Clear()
    foreach ($file in $files | Where-Object Extension -In '.m3u','.m3u8') {
        try {
            $name = [IO.Path]::GetRelativePath($root, $file.FullName)
            $imported[$name] = @(Read-Playlist $file.FullName)
        } catch { $script:status = 'One or more playlists could not be read.' }
    }
}

function Update-View {
    $items = switch ($source) {
        Queue { $queue.ToArray() }
        Favorites { $tracks | Where-Object { $stars.Contains($_.Path) } }
        Folders {
            if ($collection) { $tracks | Where-Object Folder -EQ $collection }
            else {
                $tracks | Group-Object Folder | Sort-Object Name | ForEach-Object {
                    [pscustomobject]@{ Name = $_.Name; Info = "$($_.Count) tracks"; Kind = 'Folder' }
                }
            }
        }
        Playlists {
            if ($collection) {
                $paths = if ($playlists.ContainsKey($collection)) { $playlists[$collection] } else { $imported[$collection] }
                foreach ($path in $paths) { if ($path -and $byPath.ContainsKey($path)) { $byPath[$path] } }
            } else {
                foreach ($name in $playlists.Keys | Sort-Object) {
                    [pscustomobject]@{ Name = $name; Info = "$(@($playlists[$name]).Count) tracks"; Kind = 'Saved' }
                }
                foreach ($name in $imported.Keys | Sort-Object) {
                    if ($playlists.ContainsKey($name)) { continue }
                    [pscustomobject]@{ Name = $name; Info = "$(@($imported[$name]).Count) tracks"; Kind = 'M3U' }
                }
            }
        }
        default { $tracks }
    }
    $script:view = @($items | Where-Object {
        !$query -or ([string]($_.Relative ?? $_.Name)).Contains($query, [StringComparison]::OrdinalIgnoreCase)
    })
    if ($sort -eq 'Title' -and ($source -in 'Library','Favorites' -or ($source -eq 'Folders' -and $collection))) {
        $script:view = @($view | Sort-Object Name, Relative)
    }
    $script:cursor = [Math]::Clamp($cursor, 0, [Math]::Max(0, $view.Count - 1))
}

function Update-LibraryIfChanged {
    if (!$libraryMonitor -or !$libraryMonitor.TakeChange()) { return }
    $previousCount = $tracks.Count
    $selected = if ($view.Count) { $view[$cursor] }
    Read-Library
    if ($source -ne 'Queue') {
        Update-View
        if ($selected) {
            for ($i = 0; $i -lt $view.Count; $i++) {
                if (($selected.Path -and $view[$i].Path -eq $selected.Path) -or
                    ($selected.Kind -and $view[$i].Name -eq $selected.Name)) {
                    $script:cursor = $i
                    break
                }
            }
        }
    }
    if ($previousCount -ne $tracks.Count) { $script:status = "Library updated: $($tracks.Count) tracks" }
}

function Set-View([string]$name) {
    $script:source = $name
    $script:collection = ''
    $script:query = ''
    $script:cursor = 0
    Update-View
}

function Start-Track([int]$at, [double]$position = 0) {
    if ($at -lt 0 -or $at -ge $queue.Count) { return }
    $script:index = $at
    $trail.Clear()
    $script:crest = @()
    $script:spectrum = [float[]]::new(28)
    $script:status = ''
    try {
        $audio.Open($queue[$index].Path, $position)
        $script:resume = @{ path = $queue[$index].Path; position = $position }
    } catch {
        $script:status = 'Cannot open this file or audio device. Use N to try the next track.'
    }
}

function Play-Selection {
    if (!$view.Count) { return }
    $selected = $view[$cursor]
    if ($selected.Kind) {
        $script:collection = $selected.Name
        $script:cursor = 0
        $script:query = ''
        Update-View
        return
    }
    if ($source -eq 'Queue') { Start-Track $cursor; return }
    $queue.Clear()
    if ($shuffle -and $view.Count -gt 1) {
        $queue.Add($selected)
        $rest = [Collections.Generic.List[object]]::new()
        $rest.AddRange($view)
        $rest.RemoveAt($cursor)
        $queue.AddRange(@(Get-Random -InputObject $rest.ToArray() -Count $rest.Count))
        Start-Track 0
    } else {
        $queue.AddRange($view)
        Start-Track $cursor
    }
}

function Edit-Queue([int]$step) {
    if ($source -ne 'Queue' -or !$queue.Count) { return }
    if (!$step) {
        if ($cursor -eq $index) {
            if ($audio.State -ne 'Stopped') { $script:status = 'Stop playback before removing the current track.'; return }
            $script:index = -1
            $audio.Stop()
        } elseif ($cursor -lt $index) { $script:index-- }
        $queue.RemoveAt($cursor)
    } else {
        $target = $cursor + $step
        if ($target -lt 0 -or $target -ge $queue.Count) { return }
        $item = $queue[$cursor]
        $queue[$cursor] = $queue[$target]
        $queue[$target] = $item
        if ($index -eq $cursor) { $script:index = $target }
        elseif ($index -eq $target) { $script:index = $cursor }
        $script:cursor = $target
    }
    Update-View
}

function Update-Playback {
    if ($audio.Error -and $audio.State -eq 'Stopped' -and $audio.Duration -gt 0) {
        $script:status = 'Audio device stopped. Check the Windows output device or try another track.'
        $audio.Stop()
        return
    }
    if ($index -lt 0 -or $index -ge $queue.Count) { return }
    if ($audio.Ended) {
        $script:resume = @{ path = $queue[$index].Path; position = 0 }
        if ($repeat -eq 'One') { Start-Track $index }
        elseif ($index + 1 -lt $queue.Count) { Start-Track ($index + 1) }
        elseif ($repeat -eq 'All') { Start-Track 0 }
        else { $audio.Stop(); $script:status = 'End of queue' }
    } elseif ($audio.State -ne 'Stopped') {
        $script:resume = @{ path = $queue[$index].Path; position = $audio.Position }
    }
}

function Restore-Settings {
    $hasLocalState = Test-Path -LiteralPath $store -PathType Leaf
    $sourceStore = if ($hasLocalState) { $store } else { $defaultStore }
    if (!(Test-Path -LiteralPath $sourceStore -PathType Leaf)) { return }
    try {
        $saved = Get-Content -LiteralPath $sourceStore -Raw | ConvertFrom-Json -AsHashtable
        $script:volume = [Math]::Clamp([int]($saved.volume ?? 65), 0, 100)
        if ($hasLocalState) {
            foreach ($path in $saved.favorites) { if ($path) { [void]$stars.Add($path) } }
            if ($saved.playlists) {
                foreach ($name in $saved.playlists.Keys) { $playlists[$name] = @($saved.playlists[$name]) }
            }
            foreach ($path in $saved.queue) { if ($path -and $byPath.ContainsKey($path)) { $queue.Add($byPath[$path]) } }
            $script:resume = $saved.resume
        }
        if (@($saved.eq).Count -eq 6) {
            $script:eq = [float[]]@($saved.eq | ForEach-Object { [Math]::Clamp([float]$_, -9, 9) })
            $script:eqName = $saved.eqName ?? 'Custom'
        }
        if ($saved.repeat -in 'Off','All','One') { $script:repeat = $saved.repeat }
        $script:shuffle = [bool]$saved.shuffle
        $script:theme = [Math]::Clamp([int]$saved.theme, 0, $themes.Count - 1)
        if (!$Ascii -and $saved.Contains('asciiMode')) { Set-GlyphMode ([bool]$saved.asciiMode) }
        $script:visual = [Math]::Clamp([int]$saved.visual, 0, ($visualNames.Count - 1))
        if ($saved.sort -in 'Title','Folder') { $script:sort = $saved.sort }
    } catch { $script:status = 'Some saved settings could not be read.' }
}

function Save-Settings {
    [void][IO.Directory]::CreateDirectory((Split-Path -LiteralPath $store))
    $temp = "$store.$PID.tmp"
    $state = @{
        volume = $volume; favorites = @($stars | Sort-Object); resume = $resume
        playlists = $playlists; queue = @($queue | ForEach-Object Path)
        eq = $eq; eqName = $eqName; repeat = $repeat; shuffle = $shuffle; theme = $theme; asciiMode = $asciiMode; visual = $visual; sort = $sort
    }
    [IO.File]::WriteAllText($temp, ($state | ConvertTo-Json -Depth 6))
    [IO.File]::Move($temp, $store, $true)
}

function Change-Eq([int]$delta) {
    $eq[$band] = [Math]::Clamp($eq[$band] + $delta, -9, 9)
    $script:eqName = 'Custom'
    $audio.SetEqualizer($eq)
}

function Apply-Preset([string]$name) {
    $script:eqName = $name
    $script:eq = [float[]]$presets[$name].Clone()
    $audio.SetEqualizer($eq)
}

function Set-Prompt([string]$text, [string]$value = '') {
    $script:prompt = $text
    $script:promptText = $value
}

function Submit-Prompt {
    $value = $promptText.Trim()
    $script:status = ''
    switch ($prompt) {
        'Search:' { $script:query = $value; $script:cursor = 0; Update-View }
        'Playlist name:' {
            if (!$value) { break }
            if ($playlists.ContainsKey($value) -or $imported.ContainsKey($value)) {
                $script:status = 'That playlist name already exists.'
            } else {
                $playlists[$value] = @($queue | ForEach-Object Path)
                $script:status = "Saved playlist: $value"
                Set-View 'Playlists'
            }
        }
        'M3U file path:' {
            if (!$value) { break }
            try {
                $path = (Resolve-Path -LiteralPath $value.Trim('"')).Path
                if ([IO.Path]::GetExtension($path) -notin '.m3u','.m3u8') { throw 'Expected M3U' }
                $name = [IO.Path]::GetFileNameWithoutExtension($path)
                $matched = @(Read-Playlist $path)
                if (!$matched.Count) { $script:status = 'No tracks from this playlist matched your Music library.' }
                elseif ($playlists.ContainsKey($name) -or $imported.ContainsKey($name)) { $script:status = 'That playlist name already exists.' }
                else { $playlists[$name] = $matched; $script:status = "Imported $($matched.Count) tracks."; Set-View 'Playlists' }
            } catch { $script:status = 'Could not read the M3U file.' }
        }
        'Type DELETE to remove saved playlist:' {
            if ($value -ceq 'DELETE') {
                $playlists.Remove($view[$cursor].Name)
                Update-View
                $script:status = 'Saved playlist removed.'
            }
        }
    }
    Set-Prompt ''
}

function Set-GlyphMode([bool]$useAscii) {
    $script:asciiMode = $useAscii
    $script:glyphs = if ($useAscii) { $asciiGlyphs } else { $unicodeGlyphs }
}

function Set-NamedTheme {
    if ($ThemeName) {
        $script:theme = [array]::IndexOf(@($themes.Name), $ThemeName)
        if ($theme -lt 0) { $script:theme = 0 }
    }
}

function Color([string]$text, [int]$fg, [int]$bg = -1) {
    if ($Preview) { return $text }
    $style = "$vt[38;5;$fg" + 'm'
    if ($bg -ge 0) { $style += "$vt[48;5;$bg" + 'm' }
    "$style$text$vt[0m"
}

function Meter([double]$value, [int]$width, [int]$color) {
    $count = [Math]::Clamp([int][Math]::Round($value * $width), 0, $width)
    (Color ($glyphs.Fill * $count) $color) + (Color ($glyphs.Rule * ($width - $count)) 240)
}

function Timecode([double]$seconds) {
    $time = [TimeSpan]::FromSeconds([Math]::Max(0, $seconds))
    if ($time.TotalHours -ge 1) { return '{0}:{1:00}:{2:00}' -f [Math]::Floor($time.TotalHours), $time.Minutes, $time.Seconds }
    '{0:00}:{1:00}' -f $time.Minutes, $time.Seconds
}

function Fit([string]$line, [int]$width) {
    $line = $line -replace '[\x00-\x1f\x7f-\x9f]', ' '
    if ($line.Length -gt $width) { return $line.Substring(0, $width - 1) + $glyphs.Truncate }
    $line.PadRight($width)
}

function Get-MediaTags($track) {
    if (!$track) { return @{} }
    if ($mediaTags.ContainsKey($track.Path)) { return $mediaTags[$track.Path] }
    $tags = @{ title = $track.Name; subtitle = $track.Folder }
    try {
        if (!$script:shell) { $script:shell = New-Object -ComObject Shell.Application }
        $dir = $shell.NameSpace((Split-Path -LiteralPath $track.Path))
        $item = $dir.ParseName((Split-Path -Path $track.Path -Leaf))
        $title = $item.ExtendedProperty('System.Title')
        if ($title) { $tags.title = [string]$title }
        $details = @(($item.ExtendedProperty('System.Music.Artist') -join ', '), $item.ExtendedProperty('System.Music.AlbumTitle')) | Where-Object { $_ }
        if ($details) { $tags.subtitle = $details -join ' / ' }
    } catch { }
    $mediaTags[$track.Path] = $tags
    $tags
}

function Format-Cover([int]$size) {
    $factor = $coverBitmap.Width / [double]$size
    $samples = @(for ($i = 0; $i -lt $size; $i++) { [int][Math]::Floor(($i + 0.5) * $factor) })
    $ramp = ' .,:;ox%#'
    for ($y = 0; $y -lt $size; $y += 2) {
        $upper = $samples[$y]
        $lower = $samples[$y + 1]
        $row = [Text.StringBuilder]::new()
        foreach ($sample in $samples) {
            $top = $coverBitmap.GetPixel($sample, $upper)
            $bottom = $coverBitmap.GetPixel($sample, $lower)
            if ($Preview) {
                $intensity = 0.2126 * ($top.R + $bottom.R) + 0.7152 * ($top.G + $bottom.G) + 0.0722 * ($top.B + $bottom.B)
                [void]$row.Append($ramp[[int][Math]::Round(8 * $intensity / 510)])
            } elseif ($asciiMode) {
                $r = ($top.R + $bottom.R) -shr 1
                $g = ($top.G + $bottom.G) -shr 1
                $b = ($top.B + $bottom.B) -shr 1
                [void]$row.Append("$vt[48;2;$r;$g;$($b)m ")
            } else {
                [void]$row.Append("$vt[38;2;$($top.R);$($top.G);$($top.B)m$vt[48;2;$($bottom.R);$($bottom.G);$($bottom.B)m▀")
            }
        }
        if (!$Preview) { [void]$row.Append("$vt[0m") }
        $row.ToString()
    }
}

function Find-TerminalArt {
    if ($CoverRenderer -eq 'Cells') { return }
    $knownTerminal = $env:WT_SESSION -or $env:TERM -match 'sixel|mlterm|foot|wezterm' -or
        $env:TERM_PROGRAM -match 'WezTerm'
    if (!$knownTerminal -and $CoverRenderer -eq 'Auto') { return }
    $reply = [Text.StringBuilder]::new()
    [Console]::Write("$vt[16t")
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($timer.ElapsedMilliseconds -lt 250) {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if (!$reply.Length -and $key.KeyChar -ne [char]27) {
                $pendingKeys.Enqueue($key)
                continue
            }
            [void]$reply.Append($key.KeyChar)
            if ($reply.ToString() -match '\x1b\[6;(\d+);(\d+)t$') {
                $cellHeight = [int]$Matches[1]
                $cellWidth = [int]$Matches[2]
                if ($cellHeight -in 6..120 -and $cellWidth -in 4..100) {
                    return @{ Width = $cellWidth; Height = $cellHeight }
                }
            }
        }
        Start-Sleep -Milliseconds 10
    }
    if ($CoverRenderer -eq 'Sixel') { return @{ Width = 8; Height = 16 } }
    # Some Windows hosts do not relay the cell-size reply through their console.
    if (!$env:WT_SESSION -or $env:TERM_PROGRAM -eq 'vscode') { return }
    if ($null -eq $script:knownWindowsSixel) {
        try {
            $script:knownWindowsSixel = [bool](Get-AppxPackage '*WindowsTerminal*' -ErrorAction Stop |
                Where-Object Version -GE ([version]'1.22') | Select-Object -First 1)
        } catch { $script:knownWindowsSixel = $false }
    }
    if ($script:knownWindowsSixel) { return @{ Width = 8; Height = 16 } }
}

function Draw-Frame([int]$width, [int]$height) {
    $script:nativeCover = $null
    if ($width -lt 44 -or $height -lt 17) { return 'Resize the terminal to at least 46 columns and 18 rows. Q exits.' }
    $palette = $themes[$theme]
    $accent = $palette.Accent
    $second = $palette.Secondary
    $wide = $width -ge 94 -and $height -ge 28
    $side = if ($wide) { [Math]::Clamp([int]($width * 0.39), 38, 51) } else { $width }
    $left = if ($wide) { $width - $side - 3 } else { $width }
    $frameLines = [Collections.Generic.List[string]]::new()
    $transport = [Collections.Generic.List[string]]::new()
    $rule = Color ($glyphs.Rule * $width) 240
    $active = if ($index -ge 0 -and $index -lt $queue.Count) { $queue[$index] }
    $tags = Get-MediaTags $active
    $coverSize = 0
    if ($active -and $height -ge 23 -and !$showHelp -and !$themeMenu) {
        if ($coverTrack -ne $active.Path) {
            $script:coverTrack = $active.Path
            if ($coverBitmap) { $coverBitmap.Dispose() }
            $resolution = if ($terminalArt) { 640 } else { 64 }
            $script:coverBitmap = Read-CoverBitmap $active.Path $resolution
            $script:coverFrameKey = ''
        }
        if ($coverBitmap) {
            # Reserve rows below the image for transport, visualization, EQ and the library.
            $reserved = if ($eqOpen -and $wide) { 27 } elseif ($wide) { 22 } else { 19 }
            $coverSize = 2 * [Math]::Min(20, [Math]::Min([Math]::Floor(($side - 2) / 2), ([Math]::Max(4, $height - $reserved))))
            $rows = $coverSize / 2
            if ($terminalArt -and !$Preview) {
                $pixels = [int][Math]::Min(640, [Math]::Min($coverSize * $terminalArt.Width, $rows * $terminalArt.Height))
                $coverKey = "Sixel/$pixels"
                if ($coverFrameKey -ne $coverKey) {
                    $script:coverSixel = Get-CoverSixel $coverBitmap $pixels
                    $script:coverFrameKey = $coverKey
                }
                $indent = [int][Math]::Floor(($side - $pixels / $terminalArt.Width) / 2)
                $column = if ($wide) { $left + 4 + $indent } else { 1 + $indent }
                $script:nativeCover = @{ Row = 4; Rows = $rows; Column = $column; Data = $coverSixel }
                for ($row = 0; $row -lt $rows; $row++) { $transport.Add('') }
            } else {
                $coverKey = "$coverSize/$asciiMode/$Preview"
                if ($coverFrameKey -ne $coverKey) {
                    $script:coverFrame = @(Format-Cover $coverSize)
                    $script:coverFrameKey = $coverKey
                }
                $indent = ' ' * [int][Math]::Floor(($side - $coverSize) / 2)
                foreach ($line in $coverFrame) { $transport.Add($indent + $line) }
            }
            $transport.Add('')
        }
    }
    $state = $audio.State
    $mode = switch ($state) { Playing { "$($glyphs.Playing) PLAYING" } Paused { "$($glyphs.Paused) PAUSED" } default { "$($glyphs.Stopped) STOPPED" } }
    $position = $audio.Position
    $duration = $audio.Duration
    $progress = if ($duration -gt 0) { $position / $duration } else { 0 }
    $elapsed = Timecode $position
    $total = Timecode $duration
    $bar = Meter $progress ([Math]::Max(1, $side - $elapsed.Length - $total.Length - 6)) $accent
    $volText = if ($muted) {'MUTE'} else {"VOL $volume%"}
    $title = $tags.title ?? 'Select a track to play'
    $transport.Add((Color (Fit " $mode" $side) $accent))
    $transport.Add((Color (Fit " $title" $side) 255))
    if ($tags.subtitle -and ($wide -or $coverSize)) {
        $transport.Add((Color (Fit " $($tags.subtitle)" $side) 249))
    }
    $transport.Add(" $elapsed  $bar  $total")
    $repeatIcon = if ($asciiMode) { 'R' } elseif ($repeat -eq 'One') { '🔂' } else { '🔁' }
    $shuffleIcon = if ($asciiMode) { 'S' } else { '🔀' }
    $shuffleText = if ($shuffle) { 'On' } else { 'Off' }
    $gap = if ($side -ge 42) { '   ' } else { ' ' }
    $transport.Add((Color (Fit " $volText$gap$repeatIcon Repeat $repeat$gap$shuffleIcon Shuffle $shuffleText" $side) 249))
    if ($wide) {
        $playback = $transport
        $transport = [Collections.Generic.List[string]]::new()
        $side -= 2
        $available = $height - 7 - $playback.Count - 2
        $border = Color $glyphs.Divider $accent
        $corners = if ($asciiMode) { '++++++' } else { '╭╮├┤╰╯' }
        $rail = $glyphs.Rule * $side
    }

    if ($visual -eq 0 -or $visual -ge 3) {
        $raw = if ($state -eq 'Playing') { $audio.Spectrum() } else { [float[]]::new(28) }
        for ($i = 0; $i -lt 28; $i++) { $spectrum[$i] = [Math]::Max([float]$raw[$i], $spectrum[$i] * 0.72) }
        $ramp = $glyphs.Spectrum
        $eqRows = if ($wide -and $available -ge 12) { 8 } else { 1 }
        $levels = if (!$wide) { 1 } else { [Math]::Clamp($available - 2 - $eqRows, 2, 24) }
        $heading = " " + $visualNames[$visual]
        if ($visual -eq 8 -and $wide) {
            $heading += '   B {0,3}%  M {1,3}%  H {2,3}%' -f ([int](100 * ($spectrum[0..8] | Measure-Object -Average).Average)), ([int](100 * ($spectrum[9..18] | Measure-Object -Average).Average)), ([int](100 * ($spectrum[19..27] | Measure-Object -Average).Average))
        }
        if ($wide) { $transport.Add((Color $heading $second)) }
        $columns = $side - 2
        $values = for ($i = 0; $i -lt $columns; $i++) {
            $sample = 27.0 * $i / ($columns - 1)
            if ($visual -eq 6) { $sample = [Math]::Abs(2 * $sample - 27) }
            $a = [int][Math]::Floor($sample)
            $fraction = $sample - $a
            (1 - $fraction) * $spectrum[$a] + $fraction * $spectrum[[Math]::Min(27, $a + 1)]
        }
        $led = if ($asciiMode) { '#' } else { '■' }
        if ($visual -eq 7) {
            $shade = if ($asciiMode) { ' .:-=+*#@' } else { ' ·░▒▓█' }
            if ($trail.Count -and $trail[0].Length -ne $columns) { $trail.Clear() }
            $trail.Insert(0, (-join $(foreach ($v in $values) { $shade[[int]($v * ($shade.Length - 1))] })))
            if ($trail.Count -gt 24) { $trail.RemoveAt(24) }
            for ($n = 0; $n -lt $levels; $n++) {
                if ($n -lt $trail.Count) {
                    $transport.Add(' ' + (Color $trail[$n] $(if ($n -lt 2) { $accent } else { $second })))
                } else { $transport.Add('') }
            }
        } else {
            if ($visual -eq 8) {
                if ($crest.Count -ne $columns) { $script:crest = [double[]]::new($columns) }
                for ($j = 0; $j -lt $columns; $j++) {
                    $crest[$j] = [Math]::Max([double]$values[$j], $crest[$j] - 0.035)
                }
            }
            for ($row = $levels - 1; $row -ge 0; $row--) {
                $depth = if ($visual -in 3,6) { [Math]::Floor([Math]::Abs($row - ($levels - 1) / 2.0)) } else { $row }
                $scale = if ($visual -in 3,6) { [Math]::Ceiling($levels / 2.0) } else { $levels }
                $j = -1
                $cells = foreach ($value in $values) {
                    $j++
                    $amount = $value * $scale - $depth
                    if ($visual -eq 8 -and $amount -le 0 -and $crest[$j] * $scale -gt $row -and $crest[$j] * $scale -le ($row + 1)) {
                        $glyphs.Rule
                    } elseif ($visual -eq 4) {
                        if ($amount -gt 0.01 -and $amount -le 1.01) { $ramp[8] } else { ' ' }
                    } elseif ($visual -eq 5) {
                        if ($amount -gt 0.04) { $led } else { ' ' }
                    } else {
                        $ramp[[Math]::Clamp([int][Math]::Round($amount * 8), 0, 8)]
                    }
                }
                $transport.Add(' ' + (Color (-join $cells) $(if ($depth -ge 2) { $second } else { $accent })))
            }
        }
        if ($wide -and $visual -eq 8) {
            $peaks = if ($state -eq 'Playing') { $audio.Peaks() } else { 0,0 }
            $meterWidth = [int][Math]::Floor(($side - 9) / 2)
            $transport.Add(" L $(Meter $peaks[0] $meterWidth $accent)   R $(Meter $peaks[1] $meterWidth $second)")
        } elseif ($wide -and $visual -eq 6) {
            $transport.Add((Color (' 16 kHz' + '40 Hz'.PadLeft([int](($side - 9)/2)).PadRight($side - 14) + '16 kHz') 245))
        } elseif ($wide) {
            $gap = ' ' * ($side - 13)
            $transport.Add((Color " 40 Hz$($gap)16 kHz" 245))
        }
    } elseif ($visual -eq 1) {
        $peaks = if ($state -eq 'Playing') { $audio.Peaks() } else { 0,0 }
        if ($wide) { $transport.Add((Color ' STEREO LEVEL' $second)) }
        $meterWidth = [int][Math]::Floor(($side - 9) / 2)
        $transport.Add(" L $(Meter $peaks[0] $meterWidth $accent)   R $(Meter $peaks[1] $meterWidth $second)")
    }
    if ($wide) { $split = $transport.Count }
    if ($wide -and $transport.Count + 8 -le $available) {
        if ($split) { $transport.Add('') }
        $transport.Add((Color " EQUALIZER / $eqName" $second))
        for ($i = 0; $i -lt $eq.Count; $i++) {
            $sliderWidth = $side - 19 - (($side - 18) % 2)
            $middle = [int][Math]::Floor($sliderWidth / 2)
            $slider = [char[]]($glyphs.Rule * $sliderWidth)
            $slider[$middle] = if ($asciiMode) {'+'} else {'┼'}
            $position = [int][Math]::Round(($eq[$i] + 9) * ($sliderWidth - 1) / 18)
            $slider[$position] = [char]$glyphs.Dot
            $pointer = if ($eqOpen -and $i -eq $band) { $glyphs.Pointer } else {' '}
            $value = '{0:+0;-0;0} dB' -f $eq[$i]
            $label = '{0} {1,4} Hz  ' -f $pointer, $bandNames[$i]
            $track = Color (-join $slider) $(if ($eqOpen -and $i -eq $band) {$accent} else {250})
            $transport.Add((Color $label 249) + $track + (Color ('  {0,5}' -f $value) 249))
        }
    } elseif ($eqOpen -or $wide) {
        $transport.Add((Color (Fit " EQ $eqName   $($bandNames[$band]) Hz   $($eq[$band]) dB" $side) $second))
    }

    if ($wide) {
        # Anchor the sound panel to the last library row.
        while ($playback.Count + $transport.Count + 2 -lt $height - 7) { $playback.Add('') }
        $playback.Add((Color ($corners[0].ToString() + $rail + $corners[1]) $accent))
        for ($n = 0; $n -lt $transport.Count; $n++) {
            $line = $transport[$n]
            if ($split -and $n -eq $split -and !$line) {
                $playback.Add((Color ($corners[2].ToString() + $rail + $corners[3]) $accent))
            } else {
                $visible = ($line -replace '\x1b\[[0-9;]*m','').Length
                $playback.Add($border + $line + (' ' * [Math]::Max(0, $side - $visible)) + $border)
            }
        }
        $playback.Add((Color ($corners[4].ToString() + $rail + $corners[5]) $accent))
        $transport = $playback
        $side += 2
    }

    $frameLines.Add((Color '  SONORA' $accent) + (Color (Fit "   $($tracks.Count) tracks | $($palette.Name)" ($width - 8)) 249))
    $frameLines.Add($rule)
    $navigation = for ($i = 0; $i -lt $tabs.Count; $i++) {
        $label = if ($width -ge 70) { $tabs[$i] } else { $tabs[$i].Substring(0, 3) }
        $label = " $($i + 1) $label "
        if ($source -eq $tabs[$i]) { Color $label 231 $palette.Selection } else { Color $label 249 }
    }
    $frameLines.Add((-join $navigation))
    if (!$wide -and !$showHelp -and !$themeMenu) {
        foreach ($line in $transport) { $frameLines.Add($line) }
        $frameLines.Add($rule)
    }
    $bodyHeight = $height - $frameLines.Count - 4
    $script:pageRows = [Math]::Max(1, $bodyHeight - 2)
    if ($showHelp) {
        $helpLines = @(
            ' SHORTCUTS                         PgUp/PgDn scroll',
            ' 1-5 / Tab     Switch view', ' Up/Down      Select track', ' PgUp/PgDn    Move one page',
            ' Enter        Open folder or play', ' Space / X    Pause or stop',
            ' Left/Right   Seek 10 seconds', ' N / P        Next / previous track',
            ' / / Esc      Search / clear filter', ' A / I        Queue / play next',
            ' [ ] / Del    Reorder / remove in Queue', ' L           Save queue as playlist',
            ' I / Del      Import / remove saved playlist', ' F / B        Favorite / resume',
            ' O / U        Sort / rescan library', ' E           Open equalizer',
            ' EQ: Left/Right band | +/- gain | P preset | 0 flat',
            ' T / C        Theme picker / next theme', ' Shift+C     Previous theme',
            ' D / W        ASCII mode / visualizer', ' M / +/-      Mute / volume',
            ' S / R        Shuffle / repeat', ' H / F1 / Esc Close help', ' Q            Quit'
        )
        foreach ($line in $helpLines | Select-Object -Skip $helpOffset -First $bodyHeight) {
            $frameLines.Add((Color (Fit $line $width) 252))
        }
    } elseif ($themeMenu) {
        $frameLines.Add((Color (Fit ' THEMES     Up/Down preview   Enter apply   Esc cancel' $width) $accent))
        $firstTheme = [Math]::Max(0, $theme - $bodyHeight + 2)
        for ($i = $firstTheme; $i -lt [Math]::Min($themes.Count, $firstTheme + $bodyHeight - 1); $i++) {
            $option = $themes[$i]
            $marker = if ($i -eq $theme) { '>' } else { ' ' }
            $name = Color (Fit " $marker $($option.Name)" 20) 231 $(if ($i -eq $theme) { $option.Selection } else { -1 })
            $frameLines.Add($name + '  ' + (Color ($glyphs.Fill * 5) $option.Accent) + ' ' + (Color ($glyphs.Fill * 5) $option.Secondary))
        }
    } else {
        $start = [Math]::Min([Math]::Max(0, $cursor - [int]($pageRows / 2)), [Math]::Max(0, $view.Count - $pageRows))
        $heading = if ($collection) { "$source / $collection" } else { $source }
        $context = if ($query) { "Search: $query" } elseif ($source -eq 'Queue') { '[ ] move  |  Del remove' } else {"$sort order  |  / search"}
        for ($row = 0; $row -lt $bodyHeight; $row++) {
            $i = $start + $row - 2
            $line = if ($row -eq 0) { Color (Fit " $heading  |  $($view.Count)" $left) $accent }
                elseif ($row -eq 1) { Color (Fit " $context" $left) 245 }
                elseif (!$view.Count -and $row -eq 2) { Color (Fit ' Nothing to show here' $left) 248 }
                elseif ($i -ge $view.Count) { ' ' * $left }
                else {
                    $item = $view[$i]
                    $pointer = if ($cursor -eq $i) { $glyphs.Pointer } else {' '}
                    $mark = if ($item.Kind) { $glyphs.Folder } elseif ($active -and $item.Path -eq $active.Path) { $glyphs.Playing } elseif ($stars.Contains($item.Path)) { $glyphs.Favorite } else { $glyphs.Bullet }
                    $nameWidth = if ($left -ge 48) { $left - 22 } else { $left - 5 }
                    $label = "$pointer $mark $(Fit $item.Name $nameWidth)"
                    if ($left -ge 48) {
                        $detail = if ($item.Kind) { $item.Info } else { $item.Folder }
                        $label += "  $(Fit $detail 15)"
                    }
                    if ($i -eq $cursor) { Color (Fit $label $left) 231 $palette.Selection } else { Color (Fit $label $left) 252 }
                }
            if ($wide) {
                $right = if ($row -lt $transport.Count) { $transport[$row] } else { '' }
                $line += (Color " $($glyphs.Divider) " 240) + $right
            }
            $frameLines.Add($line)
        }
    }
    $frameLines.Add($rule)
    $note = if ($prompt) { "$prompt $promptText$($glyphs.Prompt)" } elseif ($eqOpen) { 'EQ: Left/Right band  +/- gain  P preset  0 flat  Esc close' } elseif ($status) { $status } elseif ($wide) { 'Enter play  / search  A queue  F favorite  E equalizer  H help  Q quit' } else { 'Enter play  / search  E EQ  H help  Q quit' }
    $frameLines.Add((Color (Fit " $note" $width) $accent))
    $hint = if ($wide) { ' Space pause    Left/Right seek   N/P skip   L playlist   W visualizer   T themes' } else { ' Space pause  N/P skip  T themes  D ASCII' }
    $frameLines.Add((Color (Fit $hint $width) 245))
    $frameLines -join [Environment]::NewLine
}

function Handle-Key([ConsoleKeyInfo]$key) {
    if ($prompt) {
        switch ($key.Key) {
            Enter { Submit-Prompt }
            Escape { Set-Prompt '' }
            Backspace { if ($promptText.Length) { $script:promptText = $promptText.Substring(0, $promptText.Length - 1) } }
            default { if (![char]::IsControl($key.KeyChar)) { $script:promptText += $key.KeyChar } }
        }
        return
    }
    if ($key.Key -eq 'Q') { $script:done = $true; return }
    if ($themeMenu) {
        switch ($key.Key) {
            UpArrow { $script:theme = ($theme - 1 + $themes.Count) % $themes.Count }
            DownArrow { $script:theme = ($theme + 1) % $themes.Count }
            Home { $script:theme = 0 }
            End { $script:theme = $themes.Count - 1 }
            Enter { $script:themeMenu = $false; $script:status = "Theme: $($themes[$theme].Name)" }
            Escape { $script:theme = $themeBeforeMenu; $script:themeMenu = $false }
        }
        return
    }
    if ($key.Key -in 'H','F1' -or $key.KeyChar -eq '?' -or ($showHelp -and $key.Key -eq 'Escape')) {
        $script:showHelp = !$showHelp
        $script:helpOffset = 0
        return
    }
    if ($showHelp) {
        switch ($key.Key) {
            UpArrow { $script:helpOffset = [Math]::Max(0,$helpOffset - 1) }
            DownArrow { $script:helpOffset = [Math]::Min(21,$helpOffset + 1) }
            PageUp { $script:helpOffset = [Math]::Max(0,$helpOffset - $pageRows) }
            PageDown { $script:helpOffset = [Math]::Min(21,$helpOffset + $pageRows) }
            Home { $script:helpOffset = 0 }
        }
        return
    }
    if ($key.KeyChar -ge '1' -and $key.KeyChar -le '5') {
        Set-View $tabs[([int]$key.KeyChar - [int][char]'1')]
        return
    }
    $selected = if ($view.Count) { $view[$cursor] }
    $last = [Math]::Max(0, $view.Count - 1)
    switch ($key.Key) {
        UpArrow { $script:cursor = [Math]::Max(0, $cursor - 1) }
        DownArrow { $script:cursor = [Math]::Min($last, $cursor + 1) }
        PageUp { $script:cursor = [Math]::Max(0, $cursor - $pageRows) }
        PageDown { $script:cursor = [Math]::Min($last, $cursor + $pageRows) }
        Home { $script:cursor = 0 }
        End { $script:cursor = $last }
        Enter { Play-Selection }
        Spacebar {
            if ($audio.State -eq 'Playing') { $audio.Pause() }
            elseif ($audio.State -eq 'Paused') { $audio.Play() }
            elseif ($index -ge 0) { Start-Track $index }
            else { Play-Selection }
        }
        { $_ -in 'LeftArrow','RightArrow' } {
            $step = if ($key.Key -eq 'LeftArrow') {-1} else {1}
            if ($eqOpen) { $script:band = ($band + $step + $eq.Count) % $eq.Count }
            elseif ($audio.State -ne 'Stopped') { $audio.Seek($audio.Position + 10 * $step) }
        }
        Tab {
            $direction = if ($key.Modifiers -band [ConsoleModifiers]::Shift) {-1} else {1}
            Set-View $tabs[([array]::IndexOf($tabs, $source) + $direction + $tabs.Count) % $tabs.Count]
        }
        N { if ($queue.Count) { Start-Track (($index + 1) % $queue.Count) } }
        P {
            if ($eqOpen) {
                $names = @($presets.Keys)
                Apply-Preset $names[([array]::IndexOf($names, $eqName) + 1) % $names.Count]
            } elseif ($queue.Count) {
                if ($index -lt 0) { Start-Track ($queue.Count - 1) } elseif ($audio.Position -ge 3) { $audio.Seek(0) }
                else { Start-Track (($index + $queue.Count - 1) % $queue.Count) }
            }
        }
        X { Update-Playback; $audio.Stop(); $script:status = 'Playback stopped' }
        S { $script:shuffle = !$shuffle; $script:status = 'Shuffle applies to the next queue started from the library.' }
        R { $script:repeat = switch ($repeat) { Off {'All'} All {'One'} One {'Off'} } }
        M { $script:muted = !$muted; $audio.SetGain($volume, $muted) }
        E { $script:eqOpen = !$eqOpen; $script:status = '' }
        C {
            $direction = if ($key.Modifiers -band [ConsoleModifiers]::Shift) { -1 } else { 1 }
            $script:theme = ($theme + $direction + $themes.Count) % $themes.Count
            $script:status = "Theme: $($themes[$theme].Name)"
        }
        T { $script:themeBeforeMenu = $theme; $script:themeMenu = $true }
        D {
            Set-GlyphMode (!$asciiMode)
            $script:status = if ($asciiMode) { 'Display: ASCII interface symbols' } else { 'Display: Unicode interface symbols' }
        }
        W { $trail.Clear(); $script:crest = @(); $script:visual = ($visual + 1) % $visualNames.Count }
        A {
            if ($selected.Path -and $source -ne 'Queue') {
                $queue.Add($selected)
                $script:status = 'Added to queue'
            }
        }
        I {
            if ($source -eq 'Playlists' -and !$collection) { Set-Prompt 'M3U file path:' }
            elseif ($selected.Path -and $source -ne 'Queue') {
                $queue.Insert([Math]::Max(0, $index + 1), $selected)
                $script:status = 'Added as next track'
            }
        }
        Delete {
            if ($source -eq 'Queue') { Edit-Queue 0 }
            elseif ($selected.Kind -eq 'Saved') { Set-Prompt 'Type DELETE to remove saved playlist:' }
        }
        L {
            if ($queue.Count) { Set-Prompt 'Playlist name:' }
            else { $script:status = 'Add tracks to the queue before saving a playlist.' }
        }
        F {
            if ($selected.Path) {
                if (!$stars.Add($selected.Path)) { [void]$stars.Remove($selected.Path) }
                Update-View
            }
        }
        B {
            if ($resume -and $resume.path -and $byPath.ContainsKey($resume.path)) {
                $track = $byPath[$resume.path]
                $at = $queue.FindIndex([Predicate[object]]{ param($entry) $entry.Path -eq $track.Path })
                if ($at -lt 0) { $queue.Add($track); $at = $queue.Count - 1 }
                Start-Track $at ([double]$resume.position)
                Update-View
            } else { $script:status = 'No previous track available' }
        }
        O { $script:sort = if ($sort -eq 'Title') {'Folder'} else {'Title'}; Update-View }
        U { Read-Library; Update-View; $script:status = 'Library rescanned' }
        Escape {
            if ($eqOpen) { $script:eqOpen = $false }
            elseif ($query) { $script:query = ''; $script:cursor = 0; Update-View }
            elseif ($collection) { $script:collection = ''; $script:cursor = 0; Update-View }
            $script:status = ''
        }
    }
    switch ($key.KeyChar) {
        '/' { if ($source -ne 'Queue') { Set-Prompt 'Search:' $query } }
        '[' { Edit-Queue -1 }
        ']' { Edit-Queue 1 }
        '0' { if ($eqOpen) { Apply-Preset 'Flat' } }
        { $_ -in '+','-','=' } {
            $delta = if ($key.KeyChar -eq '-') {-1} else {1}
            if ($eqOpen) { Change-Eq $delta }
            else { $script:volume = [Math]::Clamp($volume + 5 * $delta, 0, 100); $audio.SetGain($volume, $muted) }
        }
    }
}

function Wait-Position([int]$at, [double]$position) {
    $deadline = (Get-Date).AddSeconds(6)
    do {
        Update-Playback
        if ($index -eq $at -and $audio.State -eq 'Playing' -and $audio.Position -ge $position) { return }
        Start-Sleep -Milliseconds 40
    } while ((Get-Date) -lt $deadline)
    throw "Playback test timed out. $status $($audio.Error)"
}

Read-Library
if ($Check -or $Preview) {
    try {
        $audio.SetGain(0, $true)
        if ($Preview) {
            Set-NamedTheme
            if ($tracks.Count) {
                $queue.Add($tracks[0])
                Start-Track 0
                if ($audio.State -eq 'Playing' -and $audio.Duration -gt 1) { Wait-Position 0 0.4 }
            }
            Update-View
            Draw-Frame $PreviewWidth $PreviewHeight
            return
        }
        $sample = @($tracks | Where-Object Path -Like '*.mp3' | Select-Object -First 2)
        if ($sample.Count -lt 2) { throw 'Two MP3 files are required for the sound check.' }
        $queue.AddRange($sample)
        Start-Track 0
        Wait-Position 0 0.4
        Update-View

        $theme = $themes.Count - 1
        Handle-Key ([ConsoleKeyInfo]::new('c', [ConsoleKey]::C, $false, $false, $false))
        if ($theme -ne 0) { throw 'Theme wrap check failed.' }
        Handle-Key ([ConsoleKeyInfo]::new('T', [ConsoleKey]::T, $false, $false, $false))
        Handle-Key ([ConsoleKeyInfo]::new([char]0, [ConsoleKey]::DownArrow, $false, $false, $false))
        if ($theme -ne 1 -or !$themeMenu) { throw 'Theme picker check failed.' }
        Handle-Key ([ConsoleKeyInfo]::new([char]27, [ConsoleKey]::Escape, $false, $false, $false))
        if ($theme -ne 0 -or $themeMenu) { throw 'Theme picker cancel check failed.' }
        Set-GlyphMode $true
        $showHelp = $true
        $Preview = $true
        $helpFrame = Draw-Frame 112 32
        if ($helpFrame -match '[^\x00-\x7F]' -or $helpFrame -notmatch 'H / F1 / Esc' -or $helpFrame.Contains('?')) {
            throw 'ASCII shortcut frame check failed.'
        }
        $showHelp = $false
        $Preview = $false
        if (($audio.Spectrum() | Measure-Object -Maximum).Maximum -le 0.05) { throw 'No spectral signal detected.' }
        $audio.Pause()
        if ($audio.State -ne 'Paused') { throw 'Pause check failed.' }
        $audio.Play()
        Wait-Position 0 0.45
        Apply-Preset 'Bass'
        if ($eq[0] -ne 6) { throw 'EQ preset check failed.' }
        $audio.Seek($audio.Duration - 0.65)
        Wait-Position 0 ($audio.Duration - 0.70)
        Wait-Position 1 0.25
        Set-View 'Queue'
        $cursor = 1
        Edit-Queue -1
        if ($index -ne 0 -or $queue[0].Path -ne $sample[1].Path) { throw 'Active track was lost during reorder.' }
        Set-View 'Folders'
        if (!$view[0].Kind) { throw 'Folder browse check failed.' }
        Play-Selection
        if (!$view.Count -or $view[0].Kind) { throw 'Folder open check failed.' }
        $original = $view[0]
        Handle-Key ([ConsoleKeyInfo]::new('f', [ConsoleKey]::F, $false, $false, $false))
        Set-View 'Favorites'
        if ($view.Count -ne 1 -or $view[0].Path -ne $original.Path) { throw 'Favorite toggle check failed.' }
        Handle-Key ([ConsoleKeyInfo]::new('l', [ConsoleKey]::L, $false, $false, $false))
        $promptText = 'Self-test playlist'
        Handle-Key ([ConsoleKeyInfo]::new([char]13, [ConsoleKey]::Enter, $false, $false, $false))
        if ($source -ne 'Playlists' -or @($playlists['Self-test playlist']).Count -ne 2) { throw 'Playlist save check failed.' }
        $audio.Stop()
        $tempTone = Join-Path ([IO.Path]::GetTempPath()) ("sonora-check-" + [guid]::NewGuid().ToString('N') + '.wav')
        try {
            $toneRate = 16000
            $toneBytes = $toneRate * 2 * 3
            $file = [IO.File]::Open($tempTone, [IO.FileMode]::CreateNew)
            $writer = [IO.BinaryWriter]::new($file)
            try {
                $writer.Write([Text.Encoding]::ASCII.GetBytes('RIFF'))
                $writer.Write([int](36 + $toneBytes))
                $writer.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
                $writer.Write([int]16)
                $writer.Write([int16]1)
                $writer.Write([int16]1)
                $writer.Write([int]$toneRate)
                $writer.Write([int]($toneRate * 2))
                $writer.Write([int16]2)
                $writer.Write([int16]16)
                $writer.Write([Text.Encoding]::ASCII.GetBytes('data'))
                $writer.Write([int]$toneBytes)
                $period = [int16[]]@(for ($i = 0; $i -lt 32; $i++) {
                    [int16][Math]::Round(8000 * [Math]::Sin(2 * [Math]::PI * $i / 32))
                })
                $bytes = [byte[]]::new(64)
                [Buffer]::BlockCopy($period, 0, $bytes, 0, 64)
                for ($i = 0; $i -lt ($toneBytes / 64); $i++) { $writer.Write($bytes) }
            } finally { $writer.Dispose() }
            Apply-Preset 'Flat'
            $audio.Open($tempTone, 0)
            Start-Sleep -Milliseconds 250
            $flatPeak = $audio.Peaks()[0]
            $audio.SetEqualizer([float[]]@(0,0,-9,0,0,0))
            Start-Sleep -Milliseconds 250
            $cutPeak = $audio.Peaks()[0]
            if ($flatPeak -lt 0.15 -or $cutPeak -gt ($flatPeak * 0.5)) {
                throw "EQ tone check failed. Flat $flatPeak; cut $cutPeak"
            }
        } finally {
            $audio.Stop()
            if (Test-Path -LiteralPath $tempTone) { [IO.File]::Delete($tempTone) }
        }
        "Library: $($tracks.Count) tracks, $($imported.Count) M3U playlists. Playback, spectrum, pause, seek, automatic next, queue, folders, favorites and playlists passed."
        "500 Hz EQ verified on test tone. Peak changed from $([Math]::Round($flatPeak, 3)) to $([Math]::Round($cutPeak, 3)) on -9 dB."
        $root = Join-Path ([IO.Path]::GetTempPath()) ("sonora-library-" + [guid]::NewGuid().ToString('N'))
        $child = Join-Path $root 'Album'
        $initial = Join-Path $root 'Existing.mp3'
        $added = Join-Path $child 'New song.mp3'
        [void][IO.Directory]::CreateDirectory($root)
        try {
            [IO.File]::WriteAllText($initial, '')
            Read-Library
            Set-View 'Library'
            $libraryMonitor = [TerminalMusic.LibraryMonitor]::new($root)
            [void][IO.Directory]::CreateDirectory($child)
            [IO.File]::WriteAllText($added, '')
            $deadline = (Get-Date).AddSeconds(5)
            do {
                Update-LibraryIfChanged
                if ($byPath.ContainsKey($added)) { break }
                Start-Sleep -Milliseconds 60
            } while ((Get-Date) -lt $deadline)
            if (!$byPath.ContainsKey($added) -or $view.Count -ne 2 -or $view[$cursor].Path -ne $initial) {
                throw 'Automatic library refresh or selection retention check failed.'
            }
        } finally {
            if ($libraryMonitor) { $libraryMonitor.Dispose() }
            if ([IO.File]::Exists($added)) { [IO.File]::Delete($added) }
            [IO.File]::Delete($initial)
            if ([IO.Directory]::Exists($child)) { [IO.Directory]::Delete($child) }
            [IO.Directory]::Delete($root)
        }
        'Automatic library refresh and selection retention passed.'
    } finally { $audio.Dispose() }
    return
}

Restore-Settings
Set-NamedTheme
$audio.SetGain($volume, $muted)
$audio.SetEqualizer($eq)
Update-View
$done = $false
$previousRows = @()
$previousCover = $null
$previousWidth = 0
$previousHeight = 0
$pendingKeys = [Collections.Generic.Queue[ConsoleKeyInfo]]::new()
$previousInputEncoding = [Console]::InputEncoding
$previousOutputEncoding = [Console]::OutputEncoding
try {
    [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
    [Console]::InputEncoding = [Text.UTF8Encoding]::new($false)
} catch {
    Set-GlyphMode $true
}
try {
    $libraryMonitor = [TerminalMusic.LibraryMonitor]::new($root)
    # Scan again after the watcher is armed to cover changes made during startup.
    Read-Library
    Update-View
} catch { $status = 'Automatic refresh unavailable. Use U to rescan.' }
[Console]::Write("$vt[?1049h$vt[?25l$vt[2J")
$terminalArt = Find-TerminalArt
try {
    while (!$done) {
        Update-Playback
        Update-LibraryIfChanged
        $width = [Math]::Max(1, [Console]::WindowWidth - 2)
        $height = [Console]::WindowHeight
        $resized = $width -ne $previousWidth -or $height -ne $previousHeight
        if ($resized -and $previousWidth -gt 0 -and $terminalArt) {
            $updatedMetrics = Find-TerminalArt
            if ($updatedMetrics) { $terminalArt = $updatedMetrics }
        }
        $rows = (Draw-Frame $width $height) -split '\r?\n'
        $coverChanged = $nativeCover.Row -ne $previousCover.Row -or $nativeCover.Column -ne $previousCover.Column -or
            $nativeCover.Rows -ne $previousCover.Rows -or ![object]::ReferenceEquals($nativeCover.Data, $previousCover.Data)
        $fullDraw = $resized -or $coverChanged
        $output = [Text.StringBuilder]::new()
        if ($fullDraw) { [void]$output.Append("$vt[2J") }
        for ($row = 0; $row -lt $rows.Count; $row++) {
            if (!$fullDraw -and $row -lt $previousRows.Count -and $rows[$row] -ceq $previousRows[$row]) { continue }
            [void]$output.Append("$vt[$($row + 1);1H$($rows[$row])")
            # In cover rows, the text consists only of the left pane and divider.
            if (!$nativeCover -or $row + 1 -lt $nativeCover.Row -or $row + 1 -ge $nativeCover.Row + $nativeCover.Rows) {
                [void]$output.Append("$vt[K")
            }
        }
        if (!$fullDraw -and $rows.Count -lt $previousRows.Count) {
            [void]$output.Append("$vt[$($rows.Count + 1);1H$vt[J")
        }
        if ($nativeCover -and $fullDraw) {
            [void]$output.Append("$vt[$($nativeCover.Row);$($nativeCover.Column)H$($nativeCover.Data)$vt[H")
        }
        if ($output.Length) { [Console]::Write($output.ToString()) }
        $previousRows = $rows
        $previousCover = $nativeCover
        $previousWidth = $width
        $previousHeight = $height
        if ($pendingKeys.Count -or [Console]::KeyAvailable) {
            try {
                $key = if ($pendingKeys.Count) { $pendingKeys.Dequeue() } else { [Console]::ReadKey($true) }
                Handle-Key $key
            }
            catch { $status = "Action failed: $($_.Exception.Message)" }
        } else { Start-Sleep -Milliseconds 55 }
    }
} finally {
    try { Save-Settings }
    finally {
        if ($coverBitmap) { $coverBitmap.Dispose() }
        $audio.Dispose()
        [Console]::Write("$vt[0m$vt[?25h$vt[?1049l")
        if ($libraryMonitor) { $libraryMonitor.Dispose() }
        [Console]::InputEncoding = $previousInputEncoding
        [Console]::OutputEncoding = $previousOutputEncoding
    }
}

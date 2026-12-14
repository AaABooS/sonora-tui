#requires -Version 7.0
$ErrorActionPreference = 'Stop'
if (!$IsWindows) { throw 'Run this installer on Windows.' }
$destination = Join-Path $env:LOCALAPPDATA 'Sonora'
$bin = Join-Path $HOME '.local\bin'
$launcher = Join-Path $bin 'sonora.ps1'
if ((Test-Path -LiteralPath $launcher) -and !(Select-String -LiteralPath $launcher -SimpleMatch '# Sonora repository launcher' -Quiet)) {
    throw 'A different sonora command already exists. The installer left it intact.'
}
$support = Join-Path $destination 'MusicPlayer.Audio'
[void][IO.Directory]::CreateDirectory($support)
[void][IO.Directory]::CreateDirectory($bin)
$dependencies = @(
    @{ Folder='core'; Package='naudio.core'; Version='2.2.1'; Dll='NAudio.Core.dll' }
    @{ Folder='winmm'; Package='naudio.winmm'; Version='2.2.1'; Dll='NAudio.WinMM.dll' }
    @{ Folder='wasapi'; Package='naudio.wasapi'; Version='2.2.1'; Dll='NAudio.Wasapi.dll' }
    @{ Folder='taglib'; Package='taglibsharp'; Version='2.3.0'; Dll='TagLibSharp.dll' }
)
foreach ($dependency in $dependencies) {
    $package = $dependency.Package
    $version = $dependency.Version
    $url = "https://api.nuget.org/v3-flatcontainer/$package/$version/$package.$version.nupkg"
    $target = Join-Path $support "$($dependency.Folder)\lib\netstandard2.0"
    $dll = $dependency.Dll
    $workspace = Join-Path $env:TEMP ("sonora-" + [guid]::NewGuid().ToString('N') + '.zip')
    try {
        Invoke-WebRequest -Uri $url -OutFile $workspace -TimeoutSec 60
        $zip = [IO.Compression.ZipFile]::OpenRead($workspace)
        try {
            $entry = $zip.GetEntry("lib/netstandard2.0/$dll")
            if (!$entry) { throw "Missing $dll in $package." }
            [void][IO.Directory]::CreateDirectory($target)
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, (Join-Path $target $dll), $true)
        } finally { $zip.Dispose() }
    } finally { [IO.File]::Delete($workspace) }
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'MusicPlayer.ps1') -Destination $destination -Force
foreach ($file in 'AudioEngine.cs','LibraryMonitor.cs','CoverArt.ps1','SixelEncoder.cs') {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "MusicPlayer.Audio\$file") -Destination $support -Force
}
$launcherText = @'
#requires -Version 7.0
# Sonora repository launcher
param([switch]$
$location = Get-Location
if ($location.Provider.Name -ne 'FileSystem') { throw 'Choose a filesystem folder first.' }
& (Join-Path $env:LOCALAPPDATA 'Sonora\MusicPlayer.ps1') -Root $location.ProviderPath @PSBoundParameters
'@
[IO.File]::WriteAllText($launcher, $launcherText)
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$paths = @($userPath -split ';' | Where-Object { $_ })
if ($paths -notcontains $bin) { [Environment]::SetEnvironmentVariable('Path', (($paths + $bin) -join ';'), 'User') }
if (($env:Path -split ';') -notcontains $bin) { $env:Path += ";$bin" }
Write-Host 'Installed. Run sonora in the folder you want to play.'

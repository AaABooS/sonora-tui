# Sonora

**Play the folder you're in.** Sonora is a keyboard-first terminal player for local music on Windows and Linux.

![Sonora in Solarized with a Sixel album cover, Studio visualizer and six-band equalizer](docs/terminal-preview.png)

*Solarized theme with Studio visualizer. This Linux preview uses demo tracks, simulated audio levels and an original cover encoded and decoded through Sixel.*

## Windows

In PowerShell 7:

```powershell
git clone https://github.com/AaABooS/sonora-tui.git
cd sonora-tui
./windows/install.ps1
cd ~/Music
sonora
```

The installer sets up Sonora for the current Windows user and downloads pinned NAudio and TagLibSharp libraries from NuGet. Run `sonora -Ascii` for plain symbols. Reopen any terminal that was running before a PATH change.

## Linux

On Debian or Ubuntu:

```bash
sudo apt install python3 mpv ffmpeg rustc gcc libsixel-bin
git clone https://github.com/AaABooS/sonora-tui.git
cd sonora-tui
sh linux/install.sh
export PATH="$HOME/.local/bin:$PATH"
cd ~/Music
sonora
```

If needed, add `~/.local/bin` to your shell's startup configuration. Run `sonora --ascii` for plain symbols or `sonora /path/to/album` to open a different folder.

## High-resolution album artwork

Sonora uses Sixel in compatible Windows Terminal sessions, and the Kitty graphics protocol in Kitty or WezTerm on Linux. It uses colored terminal cells when image graphics are unavailable. The artwork keeps its aspect ratio above the track details.

On Windows, use **sonora -CoverRenderer Cells** to select the cell renderer, or **sonora -CoverRenderer Sixel** to explicitly request Sixel. On Linux, the installer builds the Rust spectrum analyzer when rustc and cc are available. Sonora detects Sixel support in terminals such as Windows Terminal under WSL. Use `SONORA_COVER_RENDERER=sixel sonora` to force Sixel with img2sixel, or `SONORA_COVER_RENDERER=cells sonora` for text cells.

## Features

- Recursive library scan, live refresh, folder browsing and filename search.
- Favorites, reordering queue, M3U/M3U8 discovery, named playlists and per-folder playback resume.
- Playback progress, six-band EQ with presets, live spectrum and stereo levels.
- Album artwork above the track details in terminals with at least 23 rows. Covers scale with the available space and keep their original aspect ratio. Sonora reads embedded art first, then checks the folder for a matching image name or a file such as cover.jpg, folder.png, or front.jpg.
- Twelve themes and optional ASCII interface symbols.

| Key | Action |
| --- | --- |
| `1`–`5` | Library, folders, favorites, playlists, queue |
| `Enter`, `Space` | Play or open, pause or resume |
| `Left` / `Right`, `N` / `P` | Seek or skip |
| `/`, `F`, `B` | Search, favorite, resume last track |
| `A`, `I`, `L` | Add to queue, play next, save queue as playlist |
| `E` then `P` | Cycle Flat, Bass, Vocal, Bright, Night, Cinema, Lo-Fi, Rock, Acoustic, Electronic, Jazz, Warm, Air (0 resets to Flat) |
| `W` | Spectrum, stereo, off, mirror, skyline, LED matrix, Bass Vortex, Waterfall, Studio |
| `T`, `D`, `H`, `Q` | Themes, ASCII, help, quit |

In a wide terminal, the visualizer and equalizer share a separate panel at the bottom right. The spectrum grows up to 24 rows as space allows. Use `R` for repeat and `S` for shuffle.

In a wide terminal, Studio shows relative low, mid and high spectrum averages (B/M/H), falling peak markers and left/right meters. Bass Vortex puts bass in the center. Waterfall shows recent spectra, newest at the top.

Windows uses NAudio and Windows codecs. Linux uses mpv and FFmpeg. Both versions use paths from the local library and keep settings separately for each root folder.

## Verification

Run the Linux smoke test with `python3 tests/smoke-linux.py`. It generates WAV files and uses mpv's silent output to check playback, seek, queue progression, spectrum, EQ, playlists and refresh.

## معرفی فارسی

Sonora یک موزیک‌پلیر ترمینالی برای آهنگ‌های محلی است. بعد از نصب، از داخل پوشهٔ موسیقی فقط `sonora` را اجرا کن. برای دیدن کلیدها `H` و برای تعویض تم `T` را بزن.

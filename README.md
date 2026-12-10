# Sonora

**Play the folder you're in.** Sonora is a keyboard-first terminal player for local music on Windows and Linux.

![Sonora playing a synthetic demo library with playback progress, a live spectrum, and a six-band equalizer](docs/terminal-preview.png)

*Preview generated from the Linux renderer using synthetic audio and track names.*

## Windows

In PowerShell 7:

```powershell
git clone https://github.com/AaABooS/sonora-tui.git
cd sonora-tui
./windows/install.ps1
cd ~/Music
sonora
```

The installer sets up Sonora for the current Windows user and downloads the pinned NAudio libraries from NuGet. Run `sonora -Ascii` for plain symbols. Reopen any terminal that was running before a PATH change.

## Linux

On Debian or Ubuntu:

```bash
sudo apt install python3 mpv ffmpeg
git clone https://github.com/AaABooS/sonora-tui.git
cd sonora-tui
sh linux/install.sh
export PATH="$HOME/.local/bin:$PATH"
cd ~/Music
sonora
```

If needed, add `~/.local/bin` to your shell's startup configuration. Run `sonora --ascii` for plain symbols or `sonora /path/to/album` to open a different folder.

## Features

- Recursive library scan, live refresh, folder browsing and filename search.
- Favorites, reordering queue, M3U/M3U8 discovery, named playlists and per-folder playback resume.
- Playback progress, six-band EQ with presets, live spectrum and stereo levels.
- Twelve themes and optional ASCII interface symbols.

| Key | Action |
| --- | --- |
| `1`–`5` | Library, folders, favorites, playlists, queue |
| `Enter`, `Space` | Play or open, pause or resume |
| `Left` / `Right`, `N` / `P` | Seek or skip |
| `/`, `F`, `B` | Search, favorite, resume last track |
| `A`, `I`, `L` | Add to queue, play next, save queue as playlist |
| `E`, `W` | Equalizer and visualizer |
| `T`, `D`, `H`, `Q` | Themes, ASCII, help, quit |

Windows uses NAudio and Windows codecs. Linux uses mpv and FFmpeg. Both versions use paths from the local library and keep settings separately for each root folder.

## Verification

Run the Linux smoke test with `python3 tests/smoke-linux.py`. It generates WAV files and uses mpv's silent output to check playback, seek, queue progression, spectrum, EQ, playlists and refresh.

## معرفی فارسی

Sonora یک موزیک‌پلیر ترمینالی برای آهنگ‌های محلی است. بعد از نصب، از داخل پوشهٔ موسیقی فقط `sonora` را اجرا کن. برای دیدن کلیدها `H` و برای تعویض تم `T` را بزن.

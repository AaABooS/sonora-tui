#!/usr/bin/env python3
"""Exercise the Linux player with synthetic WAV input and render the demo frame."""
import array
import json
import math
import os
from pathlib import Path
import sys
import tempfile
import time
import wave

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "linux"))
from artwork import read_cover
from audio import Player
from sonora import PlayerUI


class RecordingScreen:
    width = 112
    height = 32

    def __init__(self):
        self.items = []

    def palette(self, name):
        self.theme = name

    def cover(self, row, column, rows, ascii_mode):
        for offset, pixels in enumerate(rows):
            self.items.append((row+offset,column,pixels,"cover"))

    def put(self, row, column, value, color=4, width=None):
        self.items.append((row,column,str(value)[:width] if width else str(value),color))


def demo_cover(path, alternate=False):
    """Write a synthetic RGB PNG with no imaging dependencies."""
    import struct
    import zlib

    size = 96
    rows = bytearray()
    for y in range(size):
        rows.append(0)
        for x in range(size):
            sunset = (x - 57)**2 + (y - 36)**2 < 23**2
            ridge = y > 63 + 13*math.sin(x/12) + 6*math.cos(x/7)
            if alternate:
                color = (25, 182, 203) if (x + y)//14 % 2 else (12, 57, 91)
            elif sunset and not ridge:
                color = (249, 121 + y, 117)
            elif ridge:
                color = (22, 38 + y//5, 76)
            else:
                color = (50 + y, 29 + y//4, 105 + x//4)
            rows.extend(color)
    def chunk(name, data):
        return struct.pack(">I",len(data)) + name + data + struct.pack(">I",zlib.crc32(name + data))
    path.write_bytes(b"\x89PNG\r\n\x1a\n" +
                     chunk(b"IHDR",struct.pack(">IIBBBBB",size,size,8,2,0,0,0)) +
                     chunk(b"IDAT",zlib.compress(rows)) + chunk(b"IEND",b""))


def tone(path, base):
    path.parent.mkdir(parents=True, exist_ok=True)
    rate = 32000
    samples = array.array("h", (
        int(7000*(math.sin(2*math.pi*base*i/rate)+0.4*math.sin(2*math.pi*900*i/rate)
                  +0.2*math.sin(2*math.pi*4000*i/rate)))
        for i in range(3*rate)
    ))
    if sys.byteorder != "little":
        samples.byteswap()
    with wave.open(str(path),"wb") as file:
        file.setparams((1,2,rate,0,"NONE","not compressed"))
        file.writeframes(samples.tobytes())


def wait(ui, predicate):
    deadline = time.monotonic() + 6
    while time.monotonic() < deadline:
        ui.update()
        if predicate():
            return
        time.sleep(0.06)
    raise AssertionError(f"Timed out: {ui.player.mode}, {ui.player.position}, {ui.status}")



def smoke_terminal(root, home, native=False):
    """Install in a disposable HOME and exercise the real curses screen."""
    import fcntl
    import pty
    import select
    import shlex
    import shutil
    import struct
    import subprocess
    import termios

    project = Path(__file__).resolve().parents[1]
    test_bin = home / "test-bin"
    test_bin.mkdir(parents=True)
    mpv = test_bin / "mpv"
    mpv.write_text(f'#!/bin/sh\nexec {shlex.quote(shutil.which("mpv"))} --ao=null "$@"\n')
    mpv.chmod(0o755)
    environment = {**os.environ, "HOME": str(home), "TERM": "xterm-256color",
                   "PATH": f"{test_bin}{os.pathsep}{os.environ['PATH']}"}
    if native == "sixel":
        environment["SONORA_COVER_RENDERER"] = "sixel"
        environment.pop("TMUX", None)
    elif native:
        environment["TERM_PROGRAM"] = "WezTerm"
        environment.pop("TMUX", None)
        environment.pop("SONORA_COVER_RENDERER", None)
    else:
        environment["SONORA_COVER_RENDERER"] = "cells"
    subprocess.run(["sh", project / "linux/install.sh"], env=environment,
                   check=True, stdout=subprocess.DEVNULL)
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 32, 113, 0, 0))
    with subprocess.Popen([home / ".local/bin/sonora"], cwd=root, env=environment,
                          stdin=slave, stdout=slave, stderr=slave) as terminal:
        os.close(slave)
        try:
            def capture(expected):
                buffer = bytearray()
                deadline = time.monotonic() + 5
                while time.monotonic() < deadline:
                    if select.select([master], [], [], 0.1)[0]:
                        try:
                            buffer.extend(os.read(master, 16384))
                        except OSError:
                            break
                    if expected in buffer:
                        return
                raise AssertionError(f"Terminal did not display {expected!r}: {buffer[-300:]!r}")
            capture(b"SONORA")
            os.write(master, b"\r")
            if native == "sixel":
                capture(b"\x1bPq")
            else:
                capture(b"\x1b_Ga=T,q=2" if native else "▀".encode())
            os.write(master, b"h")
            capture(b"Change view")
            os.write(master, b"q")
            assert terminal.wait(timeout=4) == 0
        finally:
            if terminal.poll() is None:
                terminal.kill()
            os.close(master)


def preview(ui, output):
    from unittest.mock import Mock
    from sonora import PRESETS
    names = ("First Light|Signal Fire|Soft Focus|Quiet Room|Atlas|Night Drive|Meridian|"
             "Last Train Home|Static Bloom|Glass Harbor|Lunar Tide|Driftwood|Overpass|"
             "Lighthouse|Horizon Lines|Wild Blue|Afterimage|The Fold|October Rain|"
             "Daybreak|Slow Orbit|Parallel Lines|Distant Shores|Sunday Morning|"
             "Low Sun|Outbound|Passenger|Paper Moon|Evening Air|Violet|Golden Hour|"
             "City Lights|Winter Garden|Open Water|Heat Haze|Avalon|New Moon|"
             "Reflection|Sea Change|In Transit|Cloud Atlas|Solstice|Blue Hour|"
             "Starlight|Under the Pines|Far Away").split("|")
    artists = ["Northline", "Alta Vale", "Mira West", "Kairo", "Eden Lake", "Nova Coast"]
    tracks = [ui.library.root / f"{i+1:02} - {artists[i%6]} - {name}.wav" for i,name in enumerate(names)]
    player = Mock(active=tracks[5], mode="Playing", position=109, duration=258,
                  properties={"metadata":{"title":"Night Drive","artist":"Nova Coast","album":"Late Hours"}})
    player.cover.pixels.return_value = ui.player.cover.pixels()
    player.visual.bands = [.32,.45,.58,.77,.71,.89,.67,.61,.43,.55,.48,.29,.43,.63,
                           .56,.39,.33,.41,.26,.23,.37,.31,.16,.23,.13,.09,.16,.05]
    player.visual.peaks = (.75,.61)
    demo = PlayerUI(ui.library.root, player, theme="Solarized")
    demo.library.tracks = demo.visible = demo.queue = tracks
    demo.index = demo.cursor = 5
    demo.favorites = {str(tracks[i]) for i in (1,9,13,22,31,36)}
    demo.visual = 8
    demo.crest = [.68 + .18*math.cos(i/3) for i in range(39)]
    demo.gains = PRESETS["Electronic"][:]
    demo.shuffle, demo.repeat, demo.volume = True, "All", 68
    screen = RecordingScreen()
    screen.height = 55
    demo.draw(screen)
    Path(output).write_text(json.dumps(screen.items,ensure_ascii=False),encoding="utf-8")


def main():
    with tempfile.TemporaryDirectory(prefix="sonora-test-") as directory:
        folder = Path(directory)
        os.environ["XDG_STATE_HOME"] = str(folder / "state")
        root = folder / "Demo Library"
        for name, frequency in (("Late Hours/01 - Night Drive", 80),("Late Hours/02 - Skyline", 160),
                                ("Late Hours/03 - Blue Hour", 350),("Focus/04 - Afterimage", 500),
                                ("Focus/05 - Slow Orbit", 250),("Focus/06 - Quiet Room", 120)):
            tone(root / (name+".wav"),frequency)
        import subprocess
        sidecar = root / "Late Hours" / "cover.png"
        demo_cover(sidecar)
        demo_cover(root / "Focus" / "cover.png", alternate=True)
        embedded = folder / "embedded.png"
        demo_cover(embedded, alternate=True)
        tagged = root / "Late Hours" / "tagged.mp3"
        source = root / "Late Hours" / "01 - Night Drive.wav"
        subprocess.run(["ffmpeg","-v","error","-i",source,"-i",embedded,
                        "-map","0:a","-map","1:v","-c:a","libmp3lame",
                        "-c:v","copy","-disposition:v","attached_pic",tagged], check=True)
        assert read_cover(source) == read_cover(sidecar)
        assert read_cover(tagged) == read_cover(embedded)
        assert read_cover(source) != read_cover(tagged)
        tagged.unlink()
        with Player(no_audio=True) as player:
            ui = PlayerUI(root,player)
            assert len(ui.library.tracks)==6
            ui.cursor = 3
            ui.play_selection()
            wait(ui, lambda: player.position > 0.3 and max(player.visual.bands) > 0.05)
            ui.handle("e")
            ui.handle("p")
            assert ui.gains[0] == 6 and player.command("get_property", "af")
            wait(ui, lambda: player.position > 0.35 and max(player.visual.bands) > 0.05)
            wait(ui, lambda: bool(player.cover.pixels()))
            screen = RecordingScreen()
            screen.height = 43
            ui.draw(screen)
            cover = [item for item in screen.items if item[3] == "cover"]
            assert len(cover) >= 12 and len(cover[0][2]) == 2 * len(cover)
            assert any("10k Hz" in value for _, _, value, kind in screen.items if kind != "cover")
            transport = [row for row, col, value, kind in screen.items
                         if col > 0 and kind != "cover" and "PLAYING" in value]
            assert transport and min(transport) > cover[-1][0]
            for mode in range(9):
                tall = RecordingScreen()
                tall.height = 65
                ui.draw(tall)
                panel = [(row, text) for row, col, text, kind in tall.items
                         if col > 0 and kind != "cover"]
                bottom = [row for row, text in panel if text.startswith("╰")]
                assert bottom == [tall.height - 4]
                assert any("🔁 Repeat" in text and "🔀 Shuffle" in text for _, text in panel)
                if mode == 8:
                    assert any("STUDIO" in text for _, text in panel)
                ui.handle("w")
            compact = RecordingScreen()
            compact.width, compact.height = 50, 24
            ui.draw(compact)
            compact_cover = [row for row, col, value, kind in compact.items if kind == "cover"]
            compact_transport = [row for row, col, value, kind in compact.items
                                 if kind != "cover" and "PLAYING" in value]
            assert compact_cover and compact_transport and max(compact_cover) < min(compact_transport)
            if len(sys.argv)>1:
                preview(ui, sys.argv[1])
            ui.handle(" ")
            wait(ui,lambda: player.mode=="Paused")
            ui.handle(" ")
            wait(ui,lambda: player.mode=="Playing")
            player.seek(2)
            wait(ui,lambda: ui.index==4 and player.position>0.1)
            ui.handle("5")
            ui.cursor = ui.index
            ui.handle("[")
            assert ui.index==3
            ui.handle("l")
            ui.value = "Test playlist"
            ui.handle("\n")
            assert "Test playlist" in ui.playlists
            tone(root/"New"/"07 - New track.wav",250)
            ui.next_scan = 0
            ui.update()
            assert len(ui.library.tracks)==7
        smoke_terminal(root, folder / "home")
        smoke_terminal(root, folder / "kitty-home", native=True)
        import shutil
        if shutil.which("img2sixel"):
            smoke_terminal(root, folder / "sixel-home", native="sixel")
        print("Linux smoke passed: installed curses UI, playback clock, pause/resume, seek, auto-next, EQ, spectrum, queue, playlist and refresh.")


if __name__=="__main__":
    main()

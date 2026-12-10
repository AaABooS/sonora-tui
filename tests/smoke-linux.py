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
from audio import Player
from sonora import PlayerUI


class RecordingScreen:
    width = 112
    height = 32

    def __init__(self):
        self.items = []

    def palette(self, name):
        self.theme = name

    def put(self, row, column, value, color=4, width=None):
        self.items.append((row,column,str(value)[:width] if width else str(value),color))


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



def smoke_terminal(root, home):
    """Install in a disposable HOME and exercise the real curses screen."""
    import fcntl
    import pty
    import select
    import struct
    import subprocess
    import termios

    project = Path(__file__).resolve().parents[1]
    environment = {**os.environ, "HOME": str(home), "TERM": "xterm-256color"}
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
            os.write(master, b"h")
            capture(b"Change view")
            os.write(master, b"q")
            assert terminal.wait(timeout=4) == 0
        finally:
            if terminal.poll() is None:
                terminal.kill()
            os.close(master)


def main():
    with tempfile.TemporaryDirectory(prefix="sonora-test-") as directory:
        folder = Path(directory)
        os.environ["XDG_STATE_HOME"] = str(folder / "state")
        root = folder / "Demo Library"
        for name, frequency in (("Late Hours/01 - Night Drive", 80),("Late Hours/02 - Skyline", 160),
                                ("Late Hours/03 - Blue Hour", 350),("Focus/04 - Afterimage", 500),
                                ("Focus/05 - Slow Orbit", 250),("Focus/06 - Quiet Room", 120)):
            tone(root / (name+".wav"),frequency)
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
            screen = RecordingScreen()
            ui.draw(screen)
            if len(sys.argv)>1:
                Path(sys.argv[1]).write_text(json.dumps(screen.items,ensure_ascii=False),encoding="utf-8")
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
        print("Linux smoke passed: installed curses UI, playback clock, pause/resume, seek, auto-next, EQ, spectrum, queue, playlist and refresh.")


if __name__=="__main__":
    main()

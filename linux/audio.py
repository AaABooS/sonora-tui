"""Local mpv playback and FFmpeg-based spectral analysis for Sonora."""
import array
import ctypes
import json
import math
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import threading
import time

from artwork import CoverLoader

CENTERS = (63, 180, 500, 1400, 4000, 10000)
SAMPLE_RATE = 32000
WINDOW_SIZE = 2048
WINDOW = [0.5 - 0.5 * math.cos(2 * math.pi * i / (WINDOW_SIZE - 1))
          for i in range(WINDOW_SIZE)]
REVERSED = [int(f"{i:011b}"[::-1], 2) for i in range(WINDOW_SIZE)]
STAGES = [[complex(math.cos(-2 * math.pi * i / size), math.sin(-2 * math.pi * i / size))
           for i in range(size // 2)] for size in (2 ** n for n in range(1, 12))]


def equalizer_filter(gains):
    filters = [f"equalizer=f={hz}:t=q:w=0.95:g={gain}"
               for hz, gain in zip(CENTERS, gains) if gain]
    return "lavfi=[" + ",".join(filters) + "]" if filters else ""


def spectrum(samples):
    values = [samples[i] * WINDOW[i] for i in REVERSED]
    for factors in STAGES:
        half = len(factors)
        for start in range(0, WINDOW_SIZE, half * 2):
            for i, factor in enumerate(factors):
                left = start + i
                right = left + half
                product = values[right] * factor
                values[right] = values[left] - product
                values[left] += product
    bands = []
    for band in range(28):
        low = max(1, round(40 * 400 ** (band / 28) * WINDOW_SIZE / SAMPLE_RATE))
        high = min(WINDOW_SIZE // 2, max(low + 1,
                   round(40 * 400 ** ((band + 1) / 28) * WINDOW_SIZE / SAMPLE_RATE)))
        peak = max((abs(values[i]) * 4 / WINDOW_SIZE for i in range(low, high)), default=0)
        bands.append(max(0, min(1, (20 * math.log10(max(1e-6, peak)) + 68) / 62)))
    return bands


def load_analyzer():
    try:
        analyze = ctypes.CDLL(str(Path(__file__).with_name("spectrum.so"))).analyze
    except (OSError, AttributeError):
        return None
    analyze.argtypes = [ctypes.c_char_p, ctypes.POINTER(ctypes.c_double)]
    analyze.restype = None
    return analyze


ANALYZE = load_analyzer()


class Visualizer:
    def __init__(self):
        self.bands = [0.0] * 28
        self.peaks = (0.0, 0.0)
        self.process = None
        self.worker = None
        self.key = None

    def start(self, path, position, gains):
        key = (path, tuple(gains))
        if self.key == key:
            return
        self.stop()
        command = ["ffmpeg", "-nostdin", "-loglevel", "error", "-ss", str(position),
                   "-re", "-i", str(path), "-vn"]
        filters = equalizer_filter(gains)
        if filters:
            command += ["-af", filters[7:-1]]
        command += ["-ac", "2", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-"]
        self.process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.key = key
        self.worker = threading.Thread(target=self._read, args=(self.process,), daemon=True)
        self.worker.start()

    def _read(self, process):
        result = (ctypes.c_double * 30)()
        while self.process is process:
            block = process.stdout.read(WINDOW_SIZE * 8)
            if len(block) != WINDOW_SIZE * 8:
                break
            if ANALYZE:
                ANALYZE(block, result)
                self.peaks = result[28], result[29]
                self.bands = result[:28]
                continue
            channels = array.array("f", block)
            if sys.byteorder != "little":
                channels.byteswap()
            left, right = channels[::2], channels[1::2]
            self.peaks = max(map(abs, left)), max(map(abs, right))
            self.bands = spectrum([(a + b) * 0.5 for a, b in zip(left, right)])

    def stop(self):
        process, self.process = self.process, None
        if process:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=0.4)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
            if self.worker:
                self.worker.join(timeout=0.5)
            process.stdout.close()
        self.key = None
        self.bands = [0.0] * 28
        self.peaks = (0.0, 0.0)


class Player:
    def __init__(self, no_audio=False):
        self.directory = tempfile.TemporaryDirectory(prefix="sonora-")
        self.socket = socket.socket(socket.AF_UNIX)
        self.socket.settimeout(1)
        self.pending = b""
        self.events = []
        self.properties = {}
        self.sequence = 0
        self.visual = Visualizer()
        self.cover = CoverLoader()
        self.active = None
        path = str(Path(self.directory.name) / "player.sock")
        arguments = ["mpv", "--no-config", "--idle=yes", "--no-terminal", "--no-video",
                     "--audio-display=no", "--load-scripts=no", "--load-unsafe-playlists=no",
                     "--input-ipc-server=" + path]
        if no_audio:
            arguments += ["--ao=null", "--mute=yes"]
        self.process = subprocess.Popen(arguments, stdin=subprocess.DEVNULL,
                                        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            deadline = time.monotonic() + 4
            while True:
                try:
                    self.socket.connect(path)
                    break
                except (FileNotFoundError, ConnectionRefusedError):
                    if self.process.poll() is not None or time.monotonic() >= deadline:
                        raise RuntimeError("mpv did not start its local control socket.")
                    time.sleep(0.03)
            for i, name in enumerate(("time-pos", "duration", "pause", "idle-active", "metadata")):
                self.command("observe_property", i, name)
        except Exception:
            self.close()
            raise

    def _receive(self):
        while b"\n" not in self.pending:
            chunk = self.socket.recv(65536)
            if not chunk:
                raise RuntimeError("mpv closed its control socket.")
            self.pending += chunk
        line, self.pending = self.pending.split(b"\n", 1)
        return json.loads(line)

    def _event(self, message):
        event = message.get("event")
        if event == "property-change":
            self.properties[message["name"]] = message.get("data")
        elif event == "end-file":
            self.events.append(message.get("reason"))

    def command(self, *args):
        self.sequence += 1
        self.socket.sendall((json.dumps({"command": args, "request_id": self.sequence}) + "\n").encode())
        while True:
            message = self._receive()
            if message.get("request_id") == self.sequence:
                if message.get("error") != "success":
                    raise RuntimeError(f"mpv {args[0]}: {message.get('error', 'unknown error')}")
                return message.get("data")
            self._event(message)

    def poll(self):
        # A cheap command drains all previously queued events without a reader thread.
        self.command("get_property", "idle-active")
        events, self.events = self.events, []
        return events

    @property
    def position(self):
        return self.properties.get("time-pos") or 0

    @property
    def duration(self):
        return self.properties.get("duration") or 0

    @property
    def mode(self):
        if self.properties.get("idle-active", True):
            return "Stopped"
        return "Paused" if self.properties.get("pause") else "Playing"

    def open(self, path, position=0):
        self.visual.stop()
        self.active = path
        self.cover.request(path)
        for key in ("time-pos", "duration", "metadata"):
            self.properties.pop(key, None)
        self.command("set_property", "pause", False)
        # mpv's start property works across its old and new loadfile IPC signatures.
        self.command("set_property", "start", str(position) if position > 0 else "none")
        self.command("loadfile", str(path), "replace")

    def seek(self, offset):
        self.command("seek", offset, "relative+exact")
        self.visual.stop()

    def set_eq(self, gains):
        self.command("af", "set", equalizer_filter(gains))
        self.visual.stop()

    def stop(self):
        self.visual.stop()
        self.command("stop")

    def close(self):
        self.visual.stop()
        self.cover.close()
        self.socket.close()
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=1)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        self.directory.cleanup()

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

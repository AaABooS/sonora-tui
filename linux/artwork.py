"""Read local cover art as a small RGB grid sized for terminal cells."""
from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import subprocess
import zlib

SIZE = 64
EXTENSIONS = (".jpg", ".jpeg", ".png", ".bmp", ".gif")


def _decode(path, embedded, size):
    filters = (f"scale={size}:{size}:force_original_aspect_ratio=decrease,"
               f"pad={size}:{size}:(ow-iw)/2:(oh-ih)/2:color=0x131c2c")
    try:
        process = subprocess.run(
            ["ffmpeg", "-nostdin", "-loglevel", "error", "-filter_threads", "1",
             "-i", str(path), "-map", "0:v:0" if embedded else "0:v",
             "-frames:v", "1", "-vf", filters, "-an", "-threads", "1",
             "-f", "rawvideo", "-pix_fmt", "rgb24", "-"],
            stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=3,
        )
    except (OSError, subprocess.TimeoutExpired):
        return ()
    raw = process.stdout
    if process.returncode or len(raw) != size * size * 3:
        return ()
    return tuple(tuple(tuple(raw[index:index + 3])
                       for index in range(row, row + size * 3, 3))
                 for row in range(0, len(raw), size * 3))


def read_cover(path, size=SIZE):
    path = Path(path)
    pixels = _decode(path, embedded=True, size=size)
    if pixels:
        return pixels
    try:
        images = {item.name.casefold(): item for item in path.parent.iterdir()
                  if item.suffix.lower() in EXTENSIONS and item.is_file()}
    except OSError:
        return ()
    for stem in (path.stem, "cover", "folder", "front", "album", "artwork"):
        for suffix in EXTENSIONS:
            image = images.get(stem.casefold() + suffix)
            try:
                if image and image.stat().st_size <= 20 * 1024 * 1024:
                    pixels = _decode(image, embedded=False, size=size)
                    if pixels:
                        return pixels
            except OSError:
                continue
    return ()


def cover_cells(pixels, size):
    """Sample pairs of square pixels at the resolution of the viewport."""
    samples = [int((index + 0.5) * len(pixels) / size) for index in range(size)]
    return tuple(tuple((pixels[samples[y]][x], pixels[samples[y + 1]][x])
                       for x in samples)
                 for y in range(0, size, 2))


def kitty_cover_enabled():
    return (not os.environ.get("TMUX") and
            (os.environ.get("TERM") == "xterm-kitty" or
             os.environ.get("TERM_PROGRAM") == "WezTerm") and
            os.environ.get("SONORA_COVER_RENDERER", "").lower() != "cells")


def kitty_payload(pixels, image_id, rows, columns):
    raw = bytes(channel for line in pixels for color in line for channel in color)
    data = b64encode(zlib.compress(raw)).decode("ascii")
    size = len(pixels)
    header = f"a=T,q=2,i={image_id},f=24,o=z,s={size},v={size},c={columns},r={rows},C=1"
    result = []
    for offset in range(0, len(data), 4096):
        more = int(offset + 4096 < len(data))
        command = f"{header},m={more}" if offset == 0 else f"m={more}"
        result.append(f"\x1b_G{command};{data[offset:offset+4096]}\x1b\\")
    return "".join(result)


class CoverLoader:
    def __init__(self):
        self.executor = ThreadPoolExecutor(max_workers=1, thread_name_prefix="sonora-cover")
        self.future = None
        self.path = None
        self.resolution = 384 if kitty_cover_enabled() else SIZE

    def request(self, path):
        if self.path == path:
            return
        if self.future:
            self.future.cancel()
        self.path = path
        self.future = self.executor.submit(read_cover, path, self.resolution)

    def pixels(self):
        if self.future and self.future.done():
            return self.future.result()
        return ()

    def close(self):
        self.executor.shutdown(wait=True, cancel_futures=True)

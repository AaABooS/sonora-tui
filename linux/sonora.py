#!/usr/bin/env python3
"""Sonora's Linux terminal player."""
import argparse
from collections import Counter
import curses
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import random
import shutil
import sys
import time
import unicodedata

import artwork
from artwork import cover_cells, kitty_cover_enabled, kitty_payload
from audio import Player

EXTENSIONS = {".mp3", ".flac", ".wav", ".m4a", ".aac", ".wma", ".ogg", ".opus", ".aiff", ".aif", ".alac"}
TABS = ("Library", "Folders", "Favorites", "Playlists", "Queue")
BANDS = ("63", "180", "500", "1.4k", "4k", "10k")
PRESETS = {"Flat": [0]*6, "Bass": [6,4,0,-1,0,0], "Vocal": [-3,-1,1,4,3,0],
           "Bright": [-1,0,0,1,4,5], "Night": [-4,-2,1,2,-1,-3],
           "Cinema": [4, 2, -1, 1, 2, 3],
           "Lo-Fi": [2, 3, 1, -1, -3, -5],
           "Rock": [4, 2, -2, 1, 3, 2],
           "Acoustic": [-2, 0, 2, 2, 1, 3],
           "Electronic": [5, 2, -2, -1, 2, 4],
           "Jazz": [2, 1, 0, 2, 1, 2],
           "Warm": [2, 3, 2, 0, -1, -2],
           "Air": [-2, -1, 0, 1, 2, 4]}
VISUALS = ("FREQUENCY SPECTRUM","STEREO LEVEL","OFF","MIRROR","SKYLINE","LED MATRIX","BASS VORTEX","WATERFALL","STUDIO")
THEMES = {"Aurora": (117,176,24), "Ember": (215,203,52), "Jade": (121,80,23),
          "Nord": (153,109,60), "Dracula": (141,212,54), "Solarized": (37,178,24),
          "Monokai": (154,197,58), "Ocean": (45,75,25), "Rose Pine": (217,182,95),
          "Amber": (220,208,94), "Matrix": (83,40,22), "Graphite": (252,246,238)}
HELP = ("1-5 / Tab    Change view", "Up/Down      Select; PgUp/PgDn jump",
        "Enter        Open or play; Space pauses", "Left/Right   Seek; N/P skip; X stops",
        "/            Search current view; Esc clears", "A / I        Queue track / play next",
        "Queue        [ ] reorder; Del removes", "L            Save queue as playlist",
        "F / B        Favorite / resume last track", "O / U        Sort / rescan",
        "E            EQ: arrows select, +/- gain, P preset, 0 flat",
        "W / D        Visualizer / ASCII mode", "T / C        Theme picker / next theme",
        "M / +/-      Mute / volume", "S / R        Shuffle / repeat",
        "H / F1       Help; Q exits")


def fit(value, width):
    out = []
    used = 0
    for char in str(value):
        if unicodedata.category(char).startswith("C"):
            char = " "
        size = 0 if unicodedata.combining(char) else 2 if unicodedata.east_asian_width(char) in "WF" else 1
        if used + size > width:
            break
        out.append(char)
        used += size
    return "".join(out) + " " * max(0, width - used)


def clock(seconds):
    seconds = max(0, int(seconds))
    minutes, seconds = divmod(seconds, 60)
    hours, minutes = divmod(minutes, 60)
    return (f"{hours}:" if hours else "") + f"{minutes:02}:{seconds:02}"


class Library:
    def __init__(self, root):
        self.root = root
        self.tracks = []
        self.imported = {}
        self.scan()

    def scan(self):
        tracks = []
        lists = []
        for directory, _, filenames in os.walk(self.root, followlinks=False):
            for name in filenames:
                path = Path(directory) / name
                suffix = path.suffix.lower()
                if suffix in EXTENSIONS:
                    tracks.append(path)
                elif suffix in {".m3u", ".m3u8"}:
                    lists.append(path)
        self.tracks = sorted(tracks, key=lambda path: str(path).casefold())
        known = {path: path for path in self.tracks}
        self.imported = {}
        for file in sorted(lists):
            try:
                paths = []
                for raw in file.read_text(encoding="utf-8-sig", errors="replace").splitlines():
                    line = raw.strip()
                    if line and not line.startswith("#") and "://" not in line:
                        match = known.get(Path(os.path.normpath(file.parent / line.replace("\\", "/"))))
                        if match:
                            paths.append(match)
                self.imported[str(file.relative_to(self.root))] = paths
            except OSError:
                continue


class Screen:
    def __init__(self, window):
        self.window = window
        self.theme = None
        self.cover_key = None
        self.cover_attributes = {}
        self.cell = artwork.SIXEL_CELL
        self.native_art = bool(self.cell) or kitty_cover_enabled()
        self.encoding = None
        self.image_id = (os.getpid() % 2147483646) + 1
        self.pending_image = None
        self.current_image = None
        self.resize()

    def resize(self):
        window = self.window
        self.height, self.width = window.getmaxyx()
        self.width -= 1

    def palette(self, name):
        if self.theme == name or not curses.has_colors():
            return
        self.theme = name
        accent, secondary, selection = THEMES[name]
        colors = (accent, secondary, 245, 255, 255)
        fallback = (curses.COLOR_CYAN, curses.COLOR_MAGENTA, curses.COLOR_WHITE,
                    curses.COLOR_WHITE, curses.COLOR_WHITE)
        for i, color in enumerate(colors, 1):
            fg = color if curses.COLORS >= 256 else fallback[i-1]
            bg = (selection if curses.COLORS >= 256 else curses.COLOR_BLUE) if i == 5 else -1
            curses.init_pair(i, fg, bg)

    def image(self, row, column, pixels, rows, columns):
        if self.cell:
            width, height = self.cell
            size = min(640, columns * width, rows * height)
            column += (columns - size // width) // 2
            if not self.encoding or pixels is not self.encoding[0] or size != self.encoding[1]:
                if self.encoding:
                    self.encoding[2].cancel()
                future = self.executor.submit(artwork.sixel_payload, pixels, size)
                self.encoding = (pixels, size, future)
            future = self.encoding[2]
            if not future.done():
                return
            if future.exception():
                self.native_art = False
                return
        self.pending_image = (pixels, row, column, rows, columns)

    def prepare_refresh(self):
        if self.cell and self.current_image:
            old, new = self.current_image, self.pending_image
            if not new or old[0] is not new[0] or old[1:] != new[1:]:
                self.window.clearok(True)
                self.current_image = None

    def present_image(self):
        image = self.pending_image
        self.pending_image = None
        current = self.current_image
        if image is None:
            self.clear_image()
            return
        if current and image[0] is current[0] and image[1:] == current[1:]:
            return
        self.clear_image()
        pixels, row, column, rows, columns = image
        data = self.encoding[2].result() if self.cell else kitty_payload(pixels, self.image_id, rows, columns)
        # Preserve the cursor position tracked by curses.
        sys.stdout.write(f"\x1b7\x1b[{row+1};{column+1}H{data}\x1b8")
        sys.stdout.flush()
        self.current_image = image

    def clear_image(self):
        if self.current_image and not self.cell:
            sys.stdout.write(f"\x1b_Ga=d,d=I,i={self.image_id},q=2\x1b\\")
            sys.stdout.flush()
            self.current_image = None

    def cover(self, row, column, rows, ascii_mode):
        if curses.has_colors() and curses.COLORS >= 256 and curses.COLOR_PAIRS > 6:
            if self.cover_key is None or self.cover_key[0] is not rows or self.cover_key[1] != ascii_mode:
                self.cover_key = (rows, ascii_mode)
                self.cover_attributes = self.prepare_cover_palette(rows, ascii_mode)
            glyph = " " if ascii_mode else "▀"
            for y, pixels in enumerate(rows):
                for x, colors in enumerate(pixels):
                    self.window.addstr(row + y, column + x, glyph, self.cover_attributes[colors])
            return
        ramp = " .,:;ox%#"
        for y, pixels in enumerate(rows):
            text = "".join(ramp[round(8 * sum(
                0.2126*r + 0.7152*g + 0.0722*b for r,g,b in colors) / 510)]
                           for colors in pixels)
            self.put(row + y, column, text, 4, len(text))

    @staticmethod
    def prepare_cover_palette(rows, ascii_mode):
        def cube(rgb):
            return tuple(round(channel / 51) for channel in rgb)

        def color_index(rgb):
            return 16 + rgb[0] * 36 + rgb[1] * 6 + rgb[2]

        def pair_key(pixel):
            top, bottom = pixel
            if ascii_mode:
                average = cube(tuple((a + b) / 2 for a, b in zip(top, bottom)))
                return average + average
            return cube(top) + cube(bottom)

        keys = {pixel: pair_key(pixel) for pixels in rows for pixel in pixels}
        counts = Counter(keys[pixel] for pixels in rows for pixel in pixels)
        # Python's curses color_pair accepts the first 256 pairs.
        capacity = min(curses.COLOR_PAIRS, 256) - 6
        attributes = {}
        for pair, (key, _) in enumerate(counts.most_common(capacity), start=6):
            curses.init_pair(pair, color_index(key[:3]), color_index(key[3:]))
            attributes[key] = curses.color_pair(pair)
        available = tuple(attributes)
        for key in counts.keys() - attributes.keys():
            nearest = min(available, key=lambda match: sum((a-b)**2 for a,b in zip(key,match)))
            attributes[key] = attributes[nearest]
        return {pixel: attributes[key] for pixel, key in keys.items()}

    def put(self, row, column, value, color=4, width=None):
        if row >= self.height or column >= self.width:
            return
        width = min(self.width - column, width if width is not None else self.width)
        attr = curses.color_pair(color) if curses.has_colors() else curses.A_REVERSE if color == 5 else 0
        self.window.addstr(row, column, fit(value, width), attr)


class PlayerUI:
    def __init__(self, root, player, ascii_mode=False, theme=None):
        self.library = Library(root)
        state_dir = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "sonora"
        self.state_file = state_dir / (hashlib.sha256(os.fsencode(root)).hexdigest() + ".json")
        try:
            self.data = json.loads(self.state_file.read_text())
        except (OSError, ValueError):
            self.data = {}
        self.player = player
        self.favorites = set(self.data.get("favorites", []))
        self.playlists = self.data.get("playlists", {})
        self.queue = [Path(path) for path in self.data.get("queue", []) if Path(path) in self.library.tracks]
        self.resume = self.data.get("resume")
        self.volume = max(0, min(100, self.data.get("volume", 65)))
        self.theme = theme or self.data.get("theme", "Aurora")
        if self.theme not in THEMES:
            self.theme = "Aurora"
        self.gains = list(self.data.get("eq", PRESETS["Flat"]))
        self.ascii = ascii_mode or self.data.get("ascii", False)
        self.eq_mode = self.muted = self.shuffle = self.help = self.done = False
        self.theme_before_menu = None
        self.trail, self.crest = [], []
        self.help_offset = self.band = self.visual = self.cursor = self.tab = 0
        self.pagesize = 10
        self.cover_source = None
        self.cover_size = 0
        self.cover_rows = ()
        self.repeat = "Off"
        self.sort_title = False
        self.group = self.query = self.status = self.prompt = self.value = ""
        self.index = -1
        self.visible = []
        self.scanner = None
        self.pending_scan = None
        self.next_scan = time.monotonic() + 3
        self.refresh()
        self.player.command("set_property", "volume", self.volume)
        self.player.set_eq(self.gains)

    def refresh(self):
        tab = TABS[self.tab]
        tracks = self.library.tracks
        if tab == "Queue":
            self.visible = self.queue[:]
        elif tab == "Favorites":
            self.visible = [track for track in tracks if str(track) in self.favorites]
        elif tab == "Folders":
            groups = {str(track.parent.relative_to(self.library.root)) for track in tracks}
            self.visible = [track for track in tracks if str(track.parent.relative_to(self.library.root)) == self.group] \
                if self.group else sorted(groups, key=str.casefold)
        elif tab == "Playlists":
            saved = {name: [Path(path) for path in entries if Path(path) in tracks]
                     for name, entries in self.playlists.items()}
            lists = {**self.library.imported, **saved}
            self.visible = lists.get(self.group, []) if self.group else sorted(lists, key=str.casefold)
        else:
            self.visible = tracks[:]
        if self.query and tab != "Queue":
            self.visible = [item for item in self.visible if self.query.casefold() in
                            str(item.relative_to(self.library.root) if isinstance(item, Path) else item).casefold()]
        if self.sort_title and tab in {"Library", "Folders", "Favorites"}:
            self.visible.sort(key=lambda item: (item.stem if isinstance(item, Path) else item).casefold())
        self.cursor = max(0, min(self.cursor, len(self.visible) - 1))

    def scan(self, library=None):
        self.pending_scan = None
        selected = self.visible[self.cursor] if self.visible else None
        count = len(self.library.tracks)
        self.library = library or Library(self.library.root)
        self.refresh()
        if selected in self.visible:
            self.cursor = self.visible.index(selected)
        if count != len(self.library.tracks):
            self.status = f"Library updated: {len(self.library.tracks)} tracks"

    def save(self):
        state = {"favorites": sorted(self.favorites), "playlists": self.playlists,
                 "queue": list(map(str, self.queue)), "resume": self.resume, "volume": self.volume,
                 "theme": self.theme_before_menu or self.theme, "eq": self.gains, "ascii": self.ascii}
        self.state_file.parent.mkdir(parents=True, exist_ok=True)
        temp = self.state_file.with_suffix(f".{os.getpid()}.tmp")
        temp.write_text(json.dumps(state, ensure_ascii=False, indent=2))
        temp.replace(self.state_file)

    def start(self, index, position=0):
        self.trail, self.crest = [], []
        self.index = index
        self.player.open(self.queue[index], position)
        self.status = ""
        self.resume = [str(self.queue[index]), position]

    def play_selection(self):
        if not self.visible:
            return
        selected = self.visible[self.cursor]
        if isinstance(selected, str):
            self.group, self.query, self.cursor = selected, "", 0
            self.refresh()
        elif self.tab == 4:
            self.start(self.cursor)
        else:
            self.queue = self.visible[:]
            if self.shuffle:
                self.queue.pop(self.cursor)
                random.shuffle(self.queue)
                self.queue.insert(0, selected)
            self.start(0 if self.shuffle else self.cursor)

    def update(self):
        for event in self.player.poll():
            if event == "eof" and 0 <= self.index < len(self.queue):
                if self.repeat == "One":
                    self.start(self.index)
                elif self.index + 1 < len(self.queue):
                    self.start(self.index + 1)
                elif self.repeat == "All":
                    self.start(0)
                else:
                    self.resume = [str(self.queue[self.index]), 0]
                    self.status = "End of queue"
            elif event == "error":
                self.status = "Unable to play this file or open the audio device"
        if self.player.mode == "Playing" and self.player.active:
            self.resume = [str(self.player.active), self.player.position]
            if self.visual != 2:
                self.player.visual.start(self.player.active, self.player.position, self.gains)
        elif self.player.visual.key:
            self.player.visual.stop()
        if self.pending_scan and self.pending_scan.done():
            self.scan(self.pending_scan.result())
        if time.monotonic() >= self.next_scan and not self.pending_scan:
            if self.scanner:
                self.pending_scan = self.scanner.submit(Library, self.library.root)
            else:
                self.scan()
            self.next_scan = time.monotonic() + 3

    def choose_tab(self, index):
        self.tab, self.group, self.query, self.cursor = index, "", "", 0
        self.refresh()

    def handle(self, key):
        selected = self.visible[self.cursor] if self.visible else None
        if self.prompt:
            if key == "\x1b":
                self.prompt = ""
            elif key in ("\n", "\r", curses.KEY_ENTER):
                value = self.value.strip()
                if self.prompt == "Search":
                    self.query, self.cursor = value, 0
                elif self.prompt == "Playlist name" and value:
                    if value in self.playlists or value in self.library.imported:
                        self.status = "A playlist with that name already exists"
                    else:
                        self.playlists[value] = list(map(str, self.queue))
                        self.choose_tab(3)
                        self.status = f"Saved {value}"
                elif self.prompt == "Type DELETE" and value == "DELETE" and selected in self.playlists:
                    del self.playlists[selected]
                    self.status = "Saved playlist removed"
                self.prompt = ""
                self.refresh()
            elif key in (curses.KEY_BACKSPACE, "\x7f", "\b"):
                self.value = self.value[:-1]
            elif isinstance(key, str) and key.isprintable():
                self.value += key
            return
        if key in ("q", "Q"):
            self.done = True
            return
        if self.theme_before_menu is not None:
            names = list(THEMES)
            if key in (curses.KEY_UP, curses.KEY_DOWN):
                self.theme = names[(names.index(self.theme) + (1 if key == curses.KEY_DOWN else -1)) % len(names)]
            elif key in ("\n", "\r", curses.KEY_ENTER, "\x1b"):
                if key == "\x1b":
                    self.theme = self.theme_before_menu
                self.theme_before_menu = None
            return
        if key in ("h", "H", "?", curses.KEY_F1):
            self.help, self.help_offset = not self.help, 0
            return
        if self.help:
            if key == "\x1b":
                self.help = False
            elif key in (curses.KEY_UP, curses.KEY_PPAGE):
                self.help_offset = max(0, self.help_offset - (5 if key == curses.KEY_PPAGE else 1))
            elif key in (curses.KEY_DOWN, curses.KEY_NPAGE):
                self.help_offset = min(len(HELP)-1, self.help_offset + (5 if key == curses.KEY_NPAGE else 1))
            return
        if isinstance(key, str) and key in "12345":
            self.choose_tab(int(key)-1)
        elif key == "\t":
            self.choose_tab((self.tab+1) % len(TABS))
        elif key in (curses.KEY_UP, curses.KEY_DOWN, curses.KEY_PPAGE, curses.KEY_NPAGE):
            step = {curses.KEY_UP:-1, curses.KEY_DOWN:1, curses.KEY_PPAGE:-self.pagesize, curses.KEY_NPAGE:self.pagesize}[key]
            self.cursor = max(0, min(len(self.visible)-1, self.cursor+step))
        elif key in ("\n", "\r", curses.KEY_ENTER):
            self.play_selection()
        elif key == " ":
            if self.player.mode == "Stopped":
                self.play_selection()
            else:
                self.player.command("cycle", "pause")
        elif key in (curses.KEY_LEFT, curses.KEY_RIGHT):
            step = 1 if key == curses.KEY_RIGHT else -1
            if self.eq_mode:
                self.band = (self.band + step) % len(BANDS)
            elif self.player.mode != "Stopped":
                self.player.seek(10*step)
        elif key in ("+","=","-"):
            step = -1 if key == "-" else 1
            if self.eq_mode:
                self.gains[self.band] = max(-9, min(9, self.gains[self.band]+step))
                self.player.set_eq(self.gains)
            else:
                self.volume = max(0, min(100, self.volume + 5*step))
                self.player.command("set_property", "volume", self.volume)
        elif key in ("p","0") and self.eq_mode:
            names = list(PRESETS.values())
            self.gains = names[(names.index(self.gains)+1) % len(names)][:] if key=="p" and self.gains in names else names[0][:]
            self.player.set_eq(self.gains)
        elif key in ("n","p") and self.queue:
            self.start((self.index + (1 if key == "n" else -1)) % len(self.queue))
        elif key == "x":
            self.player.stop()
        elif key == "m":
            self.muted = not self.muted
            self.player.command("set_property", "mute", self.muted)
        elif key == "s":
            self.shuffle = not self.shuffle
        elif key == "r":
            self.repeat = {"Off":"All","All":"One","One":"Off"}[self.repeat]
        elif key == "w":
            self.trail, self.crest = [], []
            self.visual = (self.visual + 1) % len(VISUALS)
            if self.visual == 2:
                self.player.visual.stop()
        elif key == "e":
            self.eq_mode = not self.eq_mode
        elif key == "d":
            self.ascii = not self.ascii
        elif key == "c":
            names = list(THEMES)
            self.theme = names[(names.index(self.theme)+1) % len(names)]
        elif key == "t":
            self.theme_before_menu = self.theme
        elif key == "o":
            self.sort_title = not self.sort_title
            self.refresh()
        elif key == "u":
            self.scan()
        elif key == "/" and self.tab != 4:
            self.prompt, self.value = "Search", self.query
        elif key == "l" and self.queue:
            self.prompt, self.value = "Playlist name", ""
        elif key == "f" and isinstance(selected, Path):
            path = str(selected)
            if path in self.favorites:
                self.favorites.remove(path)
            else:
                self.favorites.add(path)
            self.refresh()
        elif key in ("a","i") and isinstance(selected, Path) and self.tab != 4:
            self.queue.insert(self.index+1 if key == "i" else len(self.queue), selected)
            self.status = "Track added to queue"
        elif key == "b" and self.resume:
            track = Path(self.resume[0])
            if track in self.library.tracks:
                if track not in self.queue:
                    self.queue.append(track)
                self.start(self.queue.index(track), self.resume[1])
                self.refresh()
        elif key == curses.KEY_DC and self.tab == 3 and isinstance(selected,str) and selected in self.playlists:
            self.prompt, self.value = "Type DELETE", ""
        elif key in ("[","]",curses.KEY_DC) and self.tab == 4 and selected:
            current = self.cursor
            if key == curses.KEY_DC:
                if current != self.index:
                    self.queue.pop(current)
                    self.index -= int(current < self.index)
                else:
                    self.status = "The current track stays in the queue"
            else:
                other = current + (1 if key == "]" else -1)
                if 0 <= other < len(self.queue):
                    self.queue[current], self.queue[other] = self.queue[other], self.queue[current]
                    self.index = other if self.index == current else current if self.index == other else self.index
                    self.cursor = other
            self.refresh()
        elif key == "\x1b":
            if self.eq_mode:
                self.eq_mode = False
            elif self.query:
                self.query = ""
            else:
                self.group = ""
            self.cursor, self.status = 0, ""
            self.refresh()

    def draw(self, screen):
        w, h = screen.width, screen.height
        screen.palette(self.theme)
        if w < 44 or h < 13:
            screen.put(0, 0, "Resize to at least 45 columns and 13 rows.", 1)
            return
        rule, filled, pointer = ("-", "=", ">") if self.ascii else ("─", "━", "›")
        wide = w >= 93 and h >= 24
        pane = min(50, max(37, w * 39 // 100)) if wide else w
        left = w - pane - 3 if wide else w
        screen.put(0, 0, f"  SONORA   {len(self.library.tracks)} tracks | {len(self.queue)} in queue | {self.theme}", 1)
        screen.put(1, 0, rule*w, 3)
        column = 0
        for i, name in enumerate(TABS):
            label = f" {i+1} {name if w >= 70 else name[:3]} "
            screen.put(2, column, label, 5 if i == self.tab else 3, len(label))
            column += len(label)
        top = 4
        if self.help or self.theme_before_menu is not None:
            if self.help:
                for i, line in enumerate(HELP[self.help_offset:self.help_offset+h-7]):
                    screen.put(top+i, 0, "  " + line)
            else:
                screen.put(top, 0, " THEMES   Up/Down preview   Enter apply   Esc cancel", 1)
                names = list(THEMES)
                offset = max(0,names.index(self.theme)-(h-9))
                for i, name in enumerate(names[offset:offset+h-8]):
                    screen.put(top+i+1, 0, f" {pointer if name==self.theme else ' '} {name}", 5 if name==self.theme else 4)
        else:
            metadata = {str(k).casefold(): v for k,v in (self.player.properties.get("metadata") or {}).items()}
            title = metadata.get("title") or (self.player.active.stem if self.player.active else "Select a track")
            position, duration = self.player.position, self.player.duration
            amount = min(max(position/duration, 0), 1) if duration else 0
            cover = self.player.cover.pixels() if h >= 23 else ()
            column = left + 3 if wide else 0
            art_rows = 0
            if cover:
                reserved = 27 if wide and self.eq_mode else 22 if wide else 18
                size = 2 * min(20, (pane - 2) // 2, max(4, h - reserved))
                art_rows = size // 2 + 1
                art_column = column + (pane - size) // 2
                if getattr(screen, "native_art", False):
                    screen.image(top, art_column, cover, size // 2, size)
                else:
                    if self.cover_source is not cover or self.cover_size != size:
                        self.cover_source, self.cover_size = cover, size
                        if isinstance(cover, bytes):
                            offsets = [int((i + .5) * 640 / size) for i in range(size)]
                            cover = [[tuple(cover[3*(640*y+x):3*(640*y+x)+3]) for x in offsets] for y in offsets]
                        self.cover_rows = cover_cells(cover, size)
                    screen.cover(top, art_column, self.cover_rows, self.ascii)
            elapsed, total = clock(position), clock(duration)
            bar_size = max(1, pane - len(elapsed) - len(total) - 6)
            count = round(bar_size*amount)
            timing = f" {elapsed}  {filled*count}{rule*(bar_size-count)}  {total}"
            volume = "MUTE" if self.muted else f"VOL {self.volume}%"
            options = f"Shuffle {'On' if self.shuffle else 'Off'}"
            tags = " / ".join(str(metadata[k]) for k in ("artist","album") if metadata.get(k))
            transport = ([(f" {self.player.mode.upper()}",1), (f" {title}",4)]
                         if cover else [(f" {self.player.mode.upper()}  {title}",1)])
            if tags and (cover or wide):
                transport.append((" " + tags,3))
            repeat_icon = "R" if self.ascii else ("🔂" if self.repeat == "One" else "🔁")
            shuffle_icon = "S" if self.ascii else "🔀"
            gap = "   " if pane >= 42 else " "
            status_line = f" {volume}{gap}{repeat_icon} Repeat {self.repeat}{gap}{shuffle_icon} {options}"
            transport += [(timing,1), (status_line,3)]
            limit = (h - top - 3 if wide else h - 10) - art_rows
            if wide:
                playback, transport = transport, []
                pane -= 2
                available = limit - len(playback) - 2
            if self.visual not in (1, 2):
                ramp = " .,:;ox%#" if self.ascii else " ▁▂▃▄▅▆▇█"
                eq_rows = 8 if wide and available >= 12 else 1
                height = max(2, min(24, available - 2 - eq_rows)) if wide else 1
                if wide:
                    heading = " " + VISUALS[self.visual]
                    if self.visual == 8:
                        bands = self.player.visual.bands
                        for label, group in zip("BMH", (bands[:9], bands[9:19], bands[19:])):
                            heading += f"  {label} {100*sum(group)/len(group):3.0f}%"
                    transport.append((heading,2))
                columns = pane - 2
                values = []
                for i in range(columns):
                    point = 27 * i / (columns - 1)
                    if self.visual == 6:
                        point = abs(2*point-27)
                    lower = int(point)
                    fraction = point - lower
                    bands = self.player.visual.bands
                    values.append((1-fraction)*bands[lower] + fraction*bands[min(27,lower+1)])
                if self.visual == 7:
                    shade = " .:-=+*#@" if self.ascii else " ·░▒▓█"
                    if self.trail and len(self.trail[0]) != columns:
                        self.trail.clear()
                    self.trail.insert(0, "".join(shade[round(x*(len(shade)-1))] for x in values))
                    del self.trail[24:]
                elif self.visual == 8:
                    if len(self.crest) != columns:
                        self.crest = [0]*columns
                    self.crest = [max(x, peak-.035) for x,peak in zip(values,self.crest)]
                for row in reversed(range(height)):
                    if self.visual == 7:
                        age = height-row-1
                        transport.append((" " + (self.trail[age] if age < len(self.trail) else ""),1 if age < 2 else 2))
                        continue
                    depth, scale = row, height
                    if self.visual in (3,6):
                        depth, scale = abs(2*row-height+1)//2, (height+1)//2
                    amounts = [value*scale-depth for value in values]
                    if self.visual == 8:
                        line = "".join(rule if x <= 0 and row < peak*height <= row+1
                                       else ramp[min(8,max(0,round(x*8)))] for x,peak in zip(amounts,self.crest))
                    elif self.visual == 4:
                        line = "".join(ramp[8] if .01 < x <= 1.01 else " " for x in amounts)
                    elif self.visual == 5:
                        led = "#" if self.ascii else "■"
                        line = "".join(led if x > .04 else " " for x in amounts)
                    else:
                        line = "".join(ramp[min(8,max(0,round(x*8)))] for x in amounts)
                    transport.append((" " + line,2 if depth > 1 else 1))
                if wide and self.visual == 6:
                    transport.append((" 16 kHz" + "40 Hz".center(pane-14) + "16 kHz",3))
                elif wide and self.visual != 8:
                    transport.append((" 40 Hz" + " " * (pane - 13) + "16 kHz",3))
            if self.visual == 1 or (wide and self.visual == 8):
                meter_width = (pane - 9) // 2
                meters = []
                for channel, level in zip("LR", self.player.visual.peaks):
                    amount = min(meter_width, round(level * meter_width))
                    meters.append(f"{channel} {filled*amount}{rule*(meter_width-amount)}")
                transport.append((" " + "   ".join(meters),2))
            split = len(transport)
            full_eq = wide and split + 8 <= available
            if wide or self.eq_mode:
                eq_name = next((name for name, gains in PRESETS.items() if gains == self.gains),"Custom")
                if full_eq:
                    if split:
                        transport.append(("",3))
                    transport.append((f" EQUALIZER / {eq_name}",2))
                    for i, name in enumerate(BANDS):
                        slider_width = pane - 19 - ((pane - 18) % 2)
                        scale = list(rule * slider_width)
                        scale[slider_width // 2] = "+" if self.ascii else "┼"
                        scale[round((slider_width - 1) * (self.gains[i] + 9) / 18)] = "o" if self.ascii else "●"
                        active_band = self.eq_mode and i == self.band
                        label = f" {pointer if active_band else ' '} {name:>4} Hz  {''.join(scale)}  {self.gains[i]:+} dB"
                        transport.append((label,1 if active_band else 3))
                else:
                    transport.append((f" EQ {eq_name}  {BANDS[self.band]} Hz  {self.gains[self.band]:+} dB",2))
            if wide:
                corners = "++++++" if self.ascii else "╭╮├┤╰╯"
                edge = "|" if self.ascii else "│"
                start = h - 3 - len(transport) - 2
                screen.put(start, column, corners[0]+rule*pane+corners[1],1,pane+2)
                for i, (line, color) in enumerate(transport):
                    y = start + i + 1
                    if split and i == split and not line:
                        screen.put(y,column,corners[2]+rule*pane+corners[3],1,pane+2)
                    else:
                        screen.put(y,column,edge,1,1)
                        screen.put(y,column+1,line,color,pane)
                        screen.put(y,column+pane+1,edge,1,1)
                screen.put(h-4,column,corners[4]+rule*pane+corners[5],1,pane+2)
                transport = playback
                pane += 2
            for i, (line, color) in enumerate(transport[:limit]):
                screen.put(top + art_rows + i, column, line, color, pane)
            if not wide:
                top += art_rows + min(limit, len(transport))
            screen.put(top,0,f" {TABS[self.tab]}{' / '+self.group if self.group else ''} | {len(self.visible)}",1,left)
            top += 1
            screen.put(top,0,f" Search: {self.query}" if self.query else " [ ] move | Del remove" if self.tab==4 else " / search",3,left)
            top += 1
            self.pagesize = max(1,h-top-3)
            offset = min(max(0,self.cursor-self.pagesize//2),max(0,len(self.visible)-self.pagesize))
            if not self.visible:
                screen.put(top,0," No tracks to display",3,left)
            for i,item in enumerate(self.visible[offset:offset+self.pagesize],offset):
                name = item.stem if isinstance(item,Path) else item
                mark = "*" if str(item) in self.favorites else ">" if item==self.player.active else "."
                screen.put(top+i-offset,0,f" {pointer if i==self.cursor else ' '} {mark} {name}",5 if i==self.cursor else 4,left)
            if wide:
                for row in range(4,h-3):
                    screen.put(row,left+1,"|" if self.ascii else "│",3,1)
        screen.put(h-3,0,rule*w,3)
        footer = f"{self.prompt}: {self.value}_" if self.prompt else \
            "EQ: Left/Right band | +/- gain | P preset | 0 flat | Esc close" if self.eq_mode else \
            self.status or "Enter play  / search  E EQ  T themes  H help  Q quit"
        screen.put(h-2,0," "+footer,1)
        screen.put(h-1,0," Space pause  N/P skip  W visualizer  L playlist",3)

    def run(self, window):
        curses.use_default_colors()
        curses.curs_set(0)
        window.timeout(60)
        self.scanner = ThreadPoolExecutor(max_workers=1)
        screen = Screen(window)
        screen.executor = self.player.cover.executor
        try:
            while not self.done:
                window.erase()
                self.update()
                screen.resize()
                self.draw(screen)
                screen.prepare_refresh()
                window.refresh()
                screen.present_image()
                try:
                    key = window.get_wch()
                except curses.error:
                    continue
                try:
                    self.handle(key)
                except (RuntimeError, OSError) as exc:
                    self.status = str(exc)
        finally:
            self.scanner.shutdown(wait=False, cancel_futures=True)
            screen.clear_image()

def main():
    parser = argparse.ArgumentParser(description="Play the current folder in Sonora.")
    parser.add_argument("folder", type=Path, nargs="?", default=Path.cwd())
    parser.add_argument("--ascii", action="store_true", help="use ASCII interface symbols")
    parser.add_argument("--theme", choices=THEMES)
    args = parser.parse_args()
    root = args.folder.expanduser().resolve()
    if not root.is_dir():
        parser.error(f"not a directory: {root}")
    missing = [command for command in ("mpv","ffmpeg") if not shutil.which(command)]
    if missing:
        parser.error("install " + " and ".join(missing) + " first")
    try:
        artwork.detect_sixel()
        with Player() as player:
            ui = PlayerUI(root, player, args.ascii, args.theme)
            try:
                curses.wrapper(ui.run)
            finally:
                ui.save()
    except (RuntimeError, OSError, curses.error) as exc:
        print(f"sonora: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())

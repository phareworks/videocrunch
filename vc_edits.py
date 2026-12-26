"""Video edit models and helpers: trim times, frame-rate halving, crop & bar detection."""
from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass
from typing import Callable, Optional, Tuple

_Y = '\033[0;33m'
_NC = '\033[0m'

# Halving 60 fps does not halve the bitrate a quality level needs: what
# changes between the frames that are left is larger. On a 4K 60 fps iPhone
# clip the halved encode came out at 0.75x the full-rate one; the ladder aims
# a little lower so the search can find that.
HALF_FPS_BITRATE = 0.65
# What scan.py expects of the halved file, from the same clip.
HALF_FPS_SIZE = 0.75

CROPDETECT_RE = re.compile(r"crop=(-?\d+):(-?\d+):(-?\d+):(-?\d+)")
CROP_SPEC_RE = re.compile(r"^\s*(\d+):(\d+):(\d+):(\d+)\s*$")

_CROPDETECT_AVAILABLE: Optional[bool] = None


def parse_time_to_seconds(time_str: Optional[str]) -> float:
    """Convert time string ([HH:]MM:SS[.fff] or SS[.fff]) to seconds."""
    if time_str is None:
        return 0.0
    raw = str(time_str).strip()
    if not raw:
        return 0.0
    try:
        if ':' in raw:
            parts = raw.split(':')
            if len(parts) == 2:
                minutes, seconds = float(parts[0]), float(parts[1])
                return max(0.0, minutes * 60.0 + seconds)
            if len(parts) == 3:
                hours, minutes, seconds = float(parts[0]), float(parts[1]), float(parts[2])
                return max(0.0, hours * 3600.0 + minutes * 60.0 + seconds)
            return 0.0
        return max(0.0, float(raw))
    except (ValueError, TypeError):
        return 0.0


@dataclass(frozen=True)
class EditRequest:
    """What was asked for on the command line, before the source is known."""
    half_fps: bool = False
    crop_bars: bool = False
    mute: bool = False
    crop: Optional[str] = None


@dataclass(frozen=True)
class Edits:
    """What the encode changes besides quality, settled for one source.

    fps: output frame rate as an ffmpeg rate ("30000/1001"), when 50/60 fps
        footage is halved. crop: "w:h:x:y" of the picture without its black
        bars. mute: no audio in the output.
    """
    fps: Optional[str] = None
    crop: Optional[str] = None
    mute: bool = False

    def video_prefix(self) -> str:
        """Filters that run before the profile's own chain (and the SSIM reference's)."""
        steps = []
        if self.crop:
            steps.append(f"crop={self.crop}")
        if self.fps:
            steps.append(f"fps={self.fps}")
        return ",".join(steps)

    def fps_value(self) -> Optional[float]:
        if not self.fps:
            return None
        n, _, d = self.fps.partition('/')
        return float(n) / float(d or 1)


def can_halve_fps(fps) -> bool:
    """48/50/60 fps: frames to spare. Slow motion (100 fps and up) has none."""
    return bool(fps) and 45 <= float(fps) < 100


def half_frame_rate(info: dict) -> Optional[str]:
    """Half of a 48/50/60 fps source's rate, or None.

    Slow-motion footage (100 fps and up) is left alone: its frames are the
    slow motion. 30 fps and below have nothing to spare.
    """
    frac = info.get('fps_frac')
    if not frac:
        return None
    n, _, d = frac.partition('/')
    try:
        num, den = int(n), int(d or 1)
    except ValueError:
        return None
    if den <= 0 or not can_halve_fps(num / den):
        return None
    return f"{num}/{den * 2}"


def parse_crop(spec: Optional[str], width: int = 0, height: int = 0) -> Optional[str]:
    """Validate and even-align a manual `W:H:X:Y` crop rectangle.

    When `width` and `height` are known (>= 2), clamps inside the display
    dimensions and returns None if the rectangle still covers the full frame.
    """
    if spec is None or not str(spec).strip():
        return None
    m = CROP_SPEC_RE.match(str(spec))
    if not m:
        raise ValueError(f"invalid --crop '{spec}': expected W:H:X:Y with non-negative integers")
    w, h, x, y = (int(v) for v in m.groups())
    if w <= 0 or h <= 0:
        raise ValueError(f"invalid --crop '{spec}': width and height must be positive")
    if width >= 2 and height >= 2:
        x = max(0, min(x, width - 2)) & ~1
        y = max(0, min(y, height - 2)) & ~1
        w = max(2, min(w, width - x)) & ~1
        h = max(2, min(h, height - y)) & ~1
        if x == 0 and y == 0 and w == (width & ~1) and h == (height & ~1):
            return None
    else:
        x = x & ~1
        y = y & ~1
        w = max(2, w & ~1)
        h = max(2, h & ~1)
    return f"{w}:{h}:{x}:{y}"


def crop_dimensions(crop: Optional[str]) -> Optional[Tuple[int, int]]:
    """Return `(width, height)` for a `W:H:X:Y` crop string, or None."""
    if not crop:
        return None
    parts = str(crop).split(":")
    if len(parts) < 2:
        return None
    try:
        w, h = int(parts[0]), int(parts[1])
    except ValueError:
        return None
    return (w, h) if w > 0 and h > 0 else None


def bars_crop(found: list, width: int, height: int) -> Optional[str]:
    """One crop from cropdetect's verdicts at several points, or None.

    The union of what each point kept, so a dark scene that looks like
    "all bars" cannot cut into the picture elsewhere; and only when every
    point saw bars of at least 2 % — a few rows of noise are not bars.
    """
    valid = [(w, h, x, y) for w, h, x, y in found if w > 0 and h > 0]
    if len(valid) < 3 or len(valid) < len(found):
        return None
    x0 = min(x for _, _, x, _ in valid)
    y0 = min(y for _, _, _, y in valid)
    x1 = max(x + w for w, _, x, _ in valid)
    y1 = max(y + h for _, h, _, y in valid)
    w, h = (x1 - x0) // 2 * 2, (y1 - y0) // 2 * 2
    if w * h < width * height * 0.5:
        return None  # more than half "bars": a dark video, not a letterbox
    if w > width * 0.98 and h > height * 0.98:
        return None
    return f"{w}:{h}:{x0}:{y0}"


def _has_cropdetect() -> bool:
    """Whether the active FFmpeg build includes the GPL cropdetect filter."""
    global _CROPDETECT_AVAILABLE
    if _CROPDETECT_AVAILABLE is not None:
        return _CROPDETECT_AVAILABLE
    try:
        result = subprocess.run(
            ['ffmpeg', '-hide_banner', '-filters'],
            capture_output=True, text=True, timeout=5
        )
        _CROPDETECT_AVAILABLE = bool(re.search(r'\bcropdetect\b', result.stdout))
    except (subprocess.SubprocessError, FileNotFoundError, OSError):
        _CROPDETECT_AVAILABLE = False
    return _CROPDETECT_AVAILABLE


def luma_frame_bbox(frame: bytes, width: int, height: int,
                    limit: int = 24) -> Optional[Tuple[int, int, int, int]]:
    """Find the active picture rectangle `(w, h, x, y)` in a raw 8-bit luma frame."""
    if width < 2 or height < 2 or len(frame) < width * height:
        return None
    row_thresh = limit * width
    y0 = 0
    while y0 < height and sum(frame[y0 * width:(y0 + 1) * width]) <= row_thresh:
        y0 += 1
    if y0 >= height:
        return None
    y1 = height
    while y1 > y0 + 1 and sum(frame[(y1 - 1) * width:y1 * width]) <= row_thresh:
        y1 -= 1

    col_thresh = limit * (y1 - y0)
    mv = memoryview(frame)
    start_off = y0 * width
    end_off = y1 * width
    x0 = 0
    while x0 < width and sum(mv[start_off + x0:end_off:width]) <= col_thresh:
        x0 += 1
    x1 = width
    while x1 > x0 + 1 and sum(mv[start_off + (x1 - 1):end_off:width]) <= col_thresh:
        x1 -= 1

    even_x0 = (x0 + 1) & ~1 if x0 > 0 else 0
    even_y0 = (y0 + 1) & ~1 if y0 > 0 else 0
    even_x1 = x1 & ~1
    even_y1 = y1 & ~1
    w = even_x1 - even_x0
    h = even_y1 - even_y0
    if w <= 0 or h <= 0:
        return None
    return (w, h, even_x0, even_y0)


def detect_black_bars_luma(path, width: int, height: int, start: float = 0.0,
                           length: float = 0.0, points: int = 5) -> Optional[str]:
    """LGPL-compatible black-bar detector using `scale` + `format=gray` rawvideo frames."""
    if width < 2 or height < 2 or length <= 2:
        return None
    pw = min(640, width) & ~1
    ph = max(2, int(round(height * pw / width)) & ~1)
    expected = pw * ph
    found = []
    for i in range(points):
        t = start + length * (i + 0.5) / points
        try:
            r = subprocess.run(
                ['ffmpeg', '-hide_banner', '-nostdin', '-v', 'error', '-ss', f'{t:.3f}',
                 '-i', str(path), '-frames:v', '1', '-an',
                 '-vf', f'scale={pw}:{ph}:flags=fast_bilinear,format=gray',
                 '-f', 'rawvideo', '-'],
                capture_output=True, timeout=120)
        except (subprocess.SubprocessError, OSError):
            continue
        if r.returncode != 0 or len(r.stdout) < expected:
            continue
        box = luma_frame_bbox(r.stdout[:expected], pw, ph)
        if not box:
            continue
        bw, bh, bx, by = box
        sx, sy = width / pw, height / ph
        rx = min(width - 2, ((int(round(bx * sx)) + 1) & ~1) if bx > 0 else 0)
        ry = min(height - 2, ((int(round(by * sy)) + 1) & ~1) if by > 0 else 0)
        rx1 = max(rx + 2, min(width, int(round((bx + bw) * sx)) & ~1))
        ry1 = max(ry + 2, min(height, int(round((by + bh) * sy)) & ~1))
        rw = (rx1 - rx) & ~1
        rh = (ry1 - ry) & ~1
        if rw > 0 and rh > 0:
            found.append((rw, rh, rx, ry))
    return bars_crop(found, width, height)


def detect_black_bars(
    path,
    info: dict,
    start: float = 0.0,
    length: Optional[float] = None,
    points: int = 5,
    *,
    has_cropdetect_fn: Optional[Callable[[], bool]] = None,
    luma_detect_fn: Optional[Callable[..., Optional[str]]] = None,
) -> Optional[str]:
    """Black bars around the picture (letterbox, pillarbox) as a crop, or None."""
    length = length if length is not None else info.get('duration') or 0
    if length <= 2:
        return None
    width = info.get('width') or 0
    height = info.get('height') or 0
    check_cropdetect = has_cropdetect_fn or _has_cropdetect
    if not check_cropdetect():
        luma_fn = luma_detect_fn or detect_black_bars_luma
        return luma_fn(path, width, height, start, length, points)
    found = []
    for i in range(points):
        t = start + length * (i + 0.5) / points
        try:
            r = subprocess.run(
                ['ffmpeg', '-hide_banner', '-nostdin', '-ss', f'{t:.3f}', '-i', str(path),
                 '-frames:v', '12', '-an', '-vf', 'cropdetect=limit=24:round=2:reset=0',
                 '-f', 'null', '-'],
                capture_output=True, text=True, timeout=120)
        except (subprocess.SubprocessError, OSError):
            return None
        hits = CROPDETECT_RE.findall(r.stderr)
        if hits:
            found.append(tuple(int(v) for v in hits[-1]))
    return bars_crop(found, width, height)


def settle_edits(
    request: Optional[EditRequest],
    info: dict,
    path,
    profile,
    start: float = 0.0,
    length: Optional[float] = None,
    *,
    detect_bars_fn: Optional[Callable[..., Optional[str]]] = None,
) -> Edits:
    """Turn the request into what this source gets, saying what was left out."""
    if request is None:
        return Edits()
    gpu_decode = '-hwaccel_output_format' in profile.get('hwaccel_input', [])
    fps = None
    if request.half_fps:
        if gpu_decode:
            print(f"{_Y}Frame rate kept:{_NC} this encoder decodes on the GPU, where fps filter does not run")
        else:
            fps = half_frame_rate(info)
            if fps is None:
                print(f"{_Y}Frame rate kept:{_NC} {info.get('fps')} fps has nothing to halve")
            else:
                print(f"{_Y}Frame rate:{_NC} {info.get('fps')} → {Edits(fps=fps).fps_value():g} fps")
    crop = None
    if request.crop:
        if gpu_decode:
            print(f"{_Y}Crop ignored:{_NC} this encoder decodes on the GPU, where crop does not run")
        else:
            crop = parse_crop(request.crop, info.get('width') or 0, info.get('height') or 0)
            if crop:
                print(f"{_Y}Crop:{_NC} {crop}")
    elif request.crop_bars:
        if gpu_decode:
            print(f"{_Y}Bars kept:{_NC} this encoder decodes on the GPU, where crop does not run")
        else:
            bars_fn = detect_bars_fn or detect_black_bars
            crop = bars_fn(path, info, start, length)
            print(f"{_Y}Black bars:{_NC} " + (f"cropped to {crop.split(':')[0]}x{crop.split(':')[1]}"
                                            if crop else "none found"))
    if request.mute:
        print(f"{_Y}Audio:{_NC} removed")
    return Edits(fps=fps, crop=crop, mute=request.mute)


def edits_bitrate_scale(edits: Edits, info: dict) -> float:
    """How much of the source bitrate the edited picture still needs."""
    scale = HALF_FPS_BITRATE if edits.fps else 1.0
    if edits.crop and info.get('width') and info.get('height'):
        w, h = (int(v) for v in edits.crop.split(':')[:2])
        scale *= (w * h) / (info['width'] * info['height'])
    return scale

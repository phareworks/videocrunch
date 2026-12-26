"""Filesystem safety helpers: atomic replace, Trash moves, staging cleanup."""
from __future__ import annotations

import glob
import os
import stat
from pathlib import Path
from typing import Optional, Tuple

from crunch_utils import output_path_for  # noqa: F401  (shared helper re-export)

_Y = '\033[0;33m'
_NC = '\033[0m'


def atomic_replace(src: Path, dst: Path) -> None:
    """Atomically rename `src` onto `dst` and clear macOS UF_HIDDEN on iCloud Drive."""
    src = Path(src)
    dst = Path(dst)
    src.replace(dst)
    hidden = getattr(stat, "UF_HIDDEN", 0)
    if hidden and hasattr(os, "chflags"):
        try:
            flags = dst.stat().st_flags
            if flags & hidden:
                os.chflags(dst, flags & ~hidden)
        except OSError:
            pass  # cosmetic: the file is there, just hidden in Finder


def should_replace(replace: bool, video_mode: str, is_trim: bool, has_crop: bool = False) -> bool:
    """Whether this run may put its result in the source's place.

    Only a plain re-encode produces the same video in a smaller file. A trim
    or manual crop is an excerpt and copy mode exists to produce a second file
    — replacing the source with either destroys what was not in the output.
    """
    return bool(replace) and video_mode == 'compress' and not is_trim and not has_crop


def plan_replacement(original: Path) -> Tuple[Optional[Path], Optional[str]]:
    """Where the finished encode would live if it replaced its source.

    The output is always mp4, so a `.mov` source is replaced by a `.mp4` file
    of the same stem. Returns (None, reason) when that name is already taken
    by a different file — `IMG_1438.mov` and `IMG_1438.mp4` side by side are
    two different videos, and replacing one must not destroy the other.
    """
    original = Path(original)
    target = original.with_suffix('.mp4')
    if target != original and target.exists():
        return (None, f"{target.name} already exists and is a different file")
    return (target, None)


def trash_root_for(path: Path) -> Optional[Path]:
    """The trash directory that serves this file's volume, or None.

    Files on the home volume go to ~/.Trash; files elsewhere go to that
    volume's own .Trashes/<uid>, which is what the Finder uses too. Both are a
    rename away, so moving a large file costs nothing — copying it across a
    volume boundary to ~/.Trash would take minutes for a 4K source.
    """
    home_trash = Path.home() / '.Trash'
    try:
        if not home_trash.is_dir():
            return None
        if path.stat().st_dev == home_trash.stat().st_dev:
            return home_trash
    except OSError:
        return None
    try:
        current = path.resolve()
        while current != current.parent and current.stat().st_dev == path.stat().st_dev:
            current = current.parent
        volume_trash = current / '.Trashes' / str(os.getuid())
        volume_trash.mkdir(parents=True, exist_ok=True)
        return volume_trash
    except OSError:
        return None


def move_to_trash(path: Path, trash_root: Optional[Path] = None) -> Optional[Path]:
    """Move a file into the trash; return where it landed, or None on failure.

    Done by hand rather than through the Finder: asking the Finder to delete a
    file reports success even when it bypasses the trash and deletes outright
    (it does exactly that for files under /private/tmp, among others). A
    failure here must leave the original in place — "kept" is always a safe
    outcome, "deleted without a copy" never is.
    """
    path = Path(path)
    root = Path(trash_root) if trash_root is not None else trash_root_for(path)
    if root is None or not root.is_dir():
        return None
    target = root / path.name
    counter = 1
    while target.exists():
        target = root / f"{path.stem} {counter}{path.suffix}"
        counter += 1
    try:
        path.rename(target)
    except OSError:
        return None
    return target


def keep_stagings_after_abort(stagings: list, is_interactive: bool, ask=None) -> bool:
    """Whether an interrupted run should leave its finished passes on disk.

    Only ever asked when someone is at the terminal to answer: an unattended
    script that dies should leave the folder as it found it, not scatter
    hundreds of megabytes of staging files nobody expects. No answer — closed
    stdin, a second Ctrl-C — means clean up.
    """
    if not stagings or not is_interactive:
        return False
    print(f"{_Y}   {len(stagings)} finished pass(es) on disk. "
          f"Keep them so the next run can reuse them? [j/N]: {_NC}", end='', flush=True)
    try:
        answer = (ask or input)()
    except (EOFError, KeyboardInterrupt):
        return False
    return str(answer).strip().lower() in ('j', 'y')


def discard_abort_leftovers(input_path: Path, is_interactive: bool, ask=None,
                            output_dir: Optional[Path] = None) -> None:
    """Clean up after an abort that struck outside an encode pass.

    A pass cleans up its own interruption, but a cancel can also land in the
    pre-search, a quality check or between two passes. The file's finished
    passes are then still on disk; same rule as inside a pass applies.
    """
    dest_dir = Path(output_dir).expanduser() if output_dir else input_path.parent
    escaped = glob.escape(input_path.stem)
    stagings = sorted(dest_dir.glob(f"{escaped}_opt._staging_q*.mp4"))
    if keep_stagings_after_abort(stagings, is_interactive, ask):
        return
    for staging in stagings:
        try:
            staging.unlink()
        except OSError:
            pass


def cleanup_staging_files(output_path: Path) -> None:
    """Remove leftover `._staging_q*` files for `output_path`."""
    output_path = Path(output_path)
    escaped = glob.escape(output_path.stem)
    for f in output_path.parent.glob(f"{escaped}._staging_q*{output_path.suffix}"):
        try:
            f.unlink()
        except OSError:
            pass

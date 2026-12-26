"""Encoder profile definitions, preset mapping, and profile selection helpers."""
from __future__ import annotations

import copy
import sys
from typing import Any, Callable, Optional

from encoders import detect_hevc_optimizer_encoder

_Y = '\033[0;33m'
_NC = '\033[0m'

# Quality ranges differ per encoder
# NVENC: CQ 0-51 (lower = better quality)
# VideoToolbox: q:v 0-100 (higher = better quality)
ENCODER_PROFILES: dict[str, dict[str, Any]] = {
    'nvenc': {
        'name': 'NVIDIA NVENC (RTX 4090)',
        'codec': 'hevc_nvenc',
        'quality_range': (24, 44, 4),  # (start, max, step) - lower is better
        'quality_direction': 1,  # +1 means increase CQ = worse quality
        'hwaccel_input': ['-hwaccel', 'cuda', '-hwaccel_output_format', 'cuda'],
        'encoder_args': [
            '-preset', 'p5',
            '-tune', 'hq',
            '-rc', 'vbr',
            '-multipass', 'fullres',   # Two-pass encode: better quality at same bitrate
            '-tier', 'high',           # High Tier: lifts bitrate ceiling 6x vs Main (critical for 4K)
            '-b_ref_mode', 'middle',
            '-bf', '4',
            '-spatial-aq', '1',
            '-temporal-aq', '1',
            '-aq-strength', '15',      # Max (was 8) - protects fine detail in dark areas
            '-weighted_pred', '1',     # Better prediction for text/UI elements
            '-rc-lookahead', '32',
        ],
        'quality_flag': '-cq',
        'video_filter': 'scale_cuda=trunc(iw/2)*2:trunc(ih/2)*2:format=yuv420p',
    },
    'videotoolbox': {
        'name': 'Apple VideoToolbox (M4 Max)',
        'codec': 'hevc_videotoolbox',
        'quality_range': (75, 45, -10),  # (start, min, step) - higher is better
        'quality_direction': -1,  # -1 means decrease q = worse quality
        'hwaccel_input': ['-hwaccel', 'videotoolbox'],  # Decode on Media Engine; system RAM handles filters/fallbacks
        'encoder_args': [
            '-profile:v', 'main',
            '-alpha_quality', '0.75',
            '-allow_sw', '0',  # Disable software fallback
            '-realtime', '0',          # Allow encoder more time -> better compression on M4 Max
            '-spatial_aq', '1',        # Spatial adaptive quantization for dark/detailed regions
            '-prio_speed', '0',        # Favor compression efficiency over raw speed
        ],
        'quality_flag': '-q:v',
        'video_filter': 'format=yuv420p,scale=trunc(iw/2)*2:trunc(ih/2)*2',
    },
    'qsv': {
        'name': 'Intel QuickSync (QSV)',
        'codec': 'hevc_qsv',
        'quality_range': (20, 32, 2),  # ICQ: lower is better quality
        'quality_direction': 1,        # +1 means increase val = worse quality
        'hwaccel_input': ['-hwaccel', 'auto'],
        'encoder_args': [
            '-preset', 'medium',
            '-look_ahead', '1',
        ],
        'quality_flag': '-global_quality',
        'video_filter': 'format=yuv420p,scale=trunc(iw/2)*2:trunc(ih/2)*2',
    },
    'vaapi': {
        'name': 'Intel/AMD VAAPI (Linux)',
        'codec': 'hevc_vaapi',
        'quality_range': (24, 34, 2),  # QP: lower is better quality
        'quality_direction': 1,        # +1 means increase QP = worse quality
        'hwaccel_input': ['-hwaccel', 'vaapi', '-hwaccel_output_format', 'vaapi', '-vaapi_device', '/dev/dri/renderD128'],
        'encoder_args': [
            '-compression_level', '20',  # Slower preset for better compression
        ],
        'quality_flag': '-qp',
        'video_filter': 'scale_vaapi=w=iw:h=ih:format=nv12',  # VAAPI needs NV12 surface
    },
    'libx265': {
        'name': 'Software (libx265 CPU)',
        'codec': 'libx265',
        'quality_range': (24, 32, 2),  # CRF: lower is better quality
        'quality_direction': 1,  # +1 means increase CRF = worse quality
        'hwaccel_input': [],  # No hardware acceleration
        'encoder_args': [
            '-threads', '0',
            '-preset', 'medium',
            '-x265-params', 'log-level=error',
        ],
        'quality_flag': '-crf',
        'video_filter': 'format=yuv420p,scale=trunc(iw/2)*2:trunc(ih/2)*2',
    },
    # --- AV1 Profiles (Experimental) ---
    'av1_software': {
        'name': 'SVT-AV1 (Software AV1)',
        'codec': 'libsvtav1',
        'quality_range': (26, 40, 2),  # CRF: lower is better
        'quality_direction': 1,
        'hwaccel_input': ['-hwaccel', 'videotoolbox'] if sys.platform == 'darwin' else [],
        'encoder_args': [
            '-preset', '6',
        ],
        'quality_flag': '-crf',
        'video_filter': 'format=yuv420p,scale=trunc(iw/2)*2:trunc(ih/2)*2',
    },
    'av1_nvenc': {
        'name': 'NVIDIA NVENC AV1 (RTX 40xx)',
        'codec': 'av1_nvenc',
        'quality_range': (28, 48, 4),  # CQ – lower is better
        'quality_direction': 1,
        'hwaccel_input': ['-hwaccel', 'cuda', '-hwaccel_output_format', 'cuda'],
        'encoder_args': [
            '-preset', 'p5',
            '-tune', 'hq',
            '-rc', 'vbr',
            '-multipass', 'fullres',
            '-tier', 'high',
            '-spatial-aq', '1',
            '-temporal-aq', '1',
            '-rc-lookahead', '32',
        ],
        'quality_flag': '-cq',
        'video_filter': 'scale_cuda=trunc(iw/2)*2:trunc(ih/2)*2:format=yuv420p',
    },
}

# --- ENCODING PRESET MAP ---
# Maps user-friendly preset names to encoder-specific ffmpeg preset strings.
# Keys are user presets: 'fast' | 'balanced' | 'best'
ENCODING_PRESET_MAP: dict[str, dict[str, str]] = {
    # libx265 (CPU software encoder)
    'libx265': {'fast': 'veryfast', 'balanced': 'medium', 'best': 'slow'},
    # NVIDIA NVENC: p1=fastest, p7=slowest/best quality
    'nvenc':   {'fast': 'p2',      'balanced': 'p5',    'best': 'p7'},
    # Intel QSV: veryfast/fast/medium/slow/veryslow
    'qsv':     {'fast': 'veryfast', 'balanced': 'medium', 'best': 'slow'},
    # AV1 NVENC inherits same as nvenc
    'av1_nvenc': {'fast': 'p2',    'balanced': 'p5',    'best': 'p7'},
    # SVT-AV1: presets are 1-13 (lower=slower/better)
    'libsvtav1': {'fast': '8',     'balanced': '6',     'best': '4'},
    # VideoToolbox / VAAPI: no standard preset arg – handled separately
}


def _set_flag(args: list[str], flag: str, value: str) -> None:
    """Replace an existing CLI flag's value or append `[flag, value]`."""
    if flag in args:
        idx = args.index(flag)
        if idx + 1 < len(args):
            args[idx + 1] = value
            return
    args.extend([flag, value])


def apply_encoding_preset(profile: dict[str, Any], preset: str) -> dict[str, Any]:
    """
    Return a modified copy of *profile* with the encoding preset applied.
    For encoders that support a -preset arg (nvenc, qsv, libx265) the mapped
    value replaces the existing entry.  For VideoToolbox / VAAPI we only
    touch the -realtime / -prio_speed / -spatial_aq flags.
    """
    profile = copy.deepcopy(profile)
    codec = profile.get('codec', '')

    # Determine encoder family from codec name
    encoder_family = None
    for family in ENCODING_PRESET_MAP:
        if family in codec:
            encoder_family = family
            break
    # Special case: hevc_nvenc -> nvenc family
    if codec == 'hevc_nvenc':
        encoder_family = 'nvenc'
    elif codec == 'hevc_qsv':
        encoder_family = 'qsv'
    elif codec == 'libx265':
        encoder_family = 'libx265'
    elif codec == 'av1_nvenc':
        encoder_family = 'av1_nvenc'
    elif codec == 'libsvtav1':
        encoder_family = 'libsvtav1'

    preset_map = ENCODING_PRESET_MAP.get(encoder_family) if encoder_family else None
    target_preset = preset_map.get(preset, 'medium') if preset_map else None

    args = profile.get('encoder_args', [])

    if target_preset:
        if '-preset' in args:
            idx = args.index('-preset')
            args[idx + 1] = target_preset
        else:
            args = ['-preset', target_preset] + args
    elif codec in ('hevc_videotoolbox', 'av1_videotoolbox', 'hevc_vaapi'):
        realtime_val = '1' if preset == 'fast' else '0'
        _set_flag(args, '-realtime', realtime_val)
        if codec == 'hevc_videotoolbox':
            if preset == 'fast':
                _set_flag(args, '-prio_speed', '1')
                _set_flag(args, '-spatial_aq', '0')
            else:
                _set_flag(args, '-prio_speed', '0')
                _set_flag(args, '-spatial_aq', '1')
        if codec == 'hevc_vaapi' and '-compression_level' in args:
            level_val = '32' if preset == 'fast' else ('20' if preset == 'best' else '24')
            idx = args.index('-compression_level')
            args[idx + 1] = level_val

    profile['encoder_args'] = args
    return profile


def select_profile(
    encoder: str = 'auto',
    codec: str = 'hevc',
    preset: str = 'balanced',
    *,
    detect_encoder_fn: Optional[Callable[[], str]] = None,
) -> dict[str, Any]:
    """The encoder profile for this machine, codec and preset (main, fit.py)."""
    detector = detect_encoder_fn or detect_hevc_optimizer_encoder
    encoder_key = detector() if encoder == 'auto' else encoder

    # AV1 codec override: map hardware encoder -> AV1 variant
    if codec == 'av1':
        av1_map = {
            'videotoolbox': 'av1_software',
            'nvenc': 'av1_nvenc',
        }
        av1_key = encoder_key if encoder_key.startswith('av1_') else av1_map.get(encoder_key)
        if av1_key and av1_key in ENCODER_PROFILES:
            print(f"{_Y}🧪 AV1 Experimental: switching from {encoder_key} → {av1_key}{_NC}")
            encoder_key = av1_key
        else:
            print(f"{_Y}⚠️  AV1 not supported for encoder '{encoder_key}', falling back to HEVC.{_NC}")

    profile = apply_encoding_preset(ENCODER_PROFILES[encoder_key], preset)
    profile['_encoder_key'] = encoder_key  # for encode-history bucketing
    profile['_target_codec'] = 'av1' if 'av1' in encoder_key else 'hevc'  # for the pre-flight gate
    return profile

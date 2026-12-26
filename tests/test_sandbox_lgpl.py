"""Tests for Stage 2 Mac App Store Sandbox & LGPL Python Engine extensions."""
import ast
import re
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).parent.parent
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

import batch  # noqa: E402
import bitrate  # noqa: E402
import concat  # noqa: E402
import crunch_utils  # noqa: E402
import fit  # noqa: E402
import gif  # noqa: E402
import scan  # noqa: E402
import videocrunch  # noqa: E402


def _make_luma_frame(width: int, height: int, fill_fn) -> bytes:
    buf = bytearray(width * height)
    for y in range(height):
        for x in range(width):
            buf[y * width + x] = fill_fn(x, y)
    return bytes(buf)


class TestLumaFrameBbox:
    def test_letterbox_bars_detected(self):
        frame = _make_luma_frame(16, 16, lambda x, y: 120 if 4 <= y < 12 else 0)
        assert videocrunch.luma_frame_bbox(frame, 16, 16) == (16, 8, 0, 4)

    def test_pillarbox_bars_detected(self):
        frame = _make_luma_frame(16, 16, lambda x, y: 120 if 4 <= x < 12 else 0)
        assert videocrunch.luma_frame_bbox(frame, 16, 16) == (8, 16, 4, 0)

    def test_full_frame_and_all_black(self):
        bright = _make_luma_frame(16, 16, lambda x, y: 100)
        assert videocrunch.luma_frame_bbox(bright, 16, 16) == (16, 16, 0, 0)
        black = _make_luma_frame(16, 16, lambda x, y: 0)
        assert videocrunch.luma_frame_bbox(black, 16, 16) is None


class TestSandboxLogDirOverride:
    def test_history_uses_videocrunch_log_dir_env(self, tmp_path, monkeypatch):
        log_dir = tmp_path / "sandbox-logs"
        monkeypatch.setenv("VIDEOCRUNCH_LOG_DIR", str(log_dir))

        assert crunch_utils.default_log_dir() == log_dir
        assert crunch_utils.resolve_history_path() == log_dir / "encode_history.jsonl"
        assert scan.EncodeHistory().path == log_dir / "encode_history.jsonl"

        record = {
            "encoder": "videotoolbox",
            "height": 1080,
            "source_kbps": 12000,
            "q": 60,
            "ssim": 0.991,
            "saved_pct": 48.0,
        }
        crunch_utils.append_encode_history(record)
        assert (log_dir / "encode_history.jsonl").exists()
        loaded = crunch_utils.read_encode_history()
        assert len(loaded) == 1
        assert loaded[0]["q"] == 60


class TestOutputDirRouting:
    def test_cli_parsers_accept_output_dir(self, tmp_path):
        out = str(tmp_path)
        assert videocrunch.build_parser().parse_args(["a.mp4", "--output-dir", out]).output_dir == out
        assert batch.build_parser().parse_args(["--files", "a.mp4", "--output-dir", out]).output_dir == out
        assert fit.build_parser().parse_args(["a.mp4", "--max-mb", "10", "--output-dir", out]).output_dir == out
        assert concat.build_parser().parse_args(["a.mp4", "b.mp4", "--output-dir", out]).output_dir == out
        assert gif.build_parser().parse_args(["a.mp4", "--output-dir", out]).output_dir == out

    def test_batch_forwards_output_dir(self, tmp_path):
        cmd = batch.build_optimizer_command("a.mp4", None, "standard", output_dir=tmp_path)
        assert "--output-dir" in cmd
        idx = cmd.index("--output-dir")
        assert cmd[idx + 1] == str(tmp_path)

    def test_helper_output_paths_use_custom_dir_and_increment(self, tmp_path):
        src = tmp_path / "src" / "clip.mov"
        out_dir = tmp_path / "out"
        out_dir.mkdir()

        fit_first = fit.output_path_for(src, 25, output_dir=out_dir)
        assert fit_first == out_dir / "clip_25MB.mp4"
        fit_first.touch()
        assert fit.output_path_for(src, 25, output_dir=out_dir) == out_dir / "clip_25MB 2.mp4"

        merge_first = concat.output_path_for(src, output_dir=out_dir)
        assert merge_first == out_dir / "clip_merged.mp4"
        merge_first.touch()
        assert concat.output_path_for(src, output_dir=out_dir) == out_dir / "clip_merged 2.mp4"

        gif_first = gif.output_path_for(src, output_dir=out_dir)
        assert gif_first == out_dir / "clip.gif"
        gif_first.touch()
        assert gif.output_path_for(src, output_dir=out_dir) == out_dir / "clip 2.gif"

    def test_prepare_encode_places_output_in_output_dir(self, tmp_path, monkeypatch):
        src_dir = tmp_path / "readonly-in"
        out_dir = tmp_path / "writable-out"
        src_dir.mkdir()
        src = src_dir / "clip.mov"
        src.write_bytes(b"\x00" * 4096)

        monkeypatch.setattr(videocrunch, "get_video_info", lambda _p: {
            "width": 1920,
            "height": 1080,
            "duration": 20.0,
            "bitrate": 25_000_000,
            "codec": "h264",
            "fps": 30.0,
        })
        monkeypatch.setattr(videocrunch, "probe_stream_inventory", lambda _p: [
            {"index": 0, "codec_type": "video", "codec_name": "h264"},
        ])
        monkeypatch.setattr(videocrunch, "available_decoders", lambda: {"h264"})
        monkeypatch.setattr(videocrunch, "analyze_bitrate", lambda *_a, **_kw: None)

        profile = videocrunch.select_profile("videotoolbox", "hevc", "balanced")
        plan = videocrunch.prepare_encode(src, profile, copy_audio=True, audio_mode="standard",
                                          force=True, output_dir=out_dir)
        assert plan is not None
        assert plan.output_path == out_dir / "clip_opt.mp4"
        assert out_dir.is_dir()


class TestMasBundlingInvariant:
    def test_engine_scripts_cover_all_local_imports(self):
        script = REPO_ROOT / "macos" / "scripts" / "embed_mas_payload.sh"
        text = script.read_text(encoding="utf-8")
        m = re.search(r"ENGINE_SCRIPTS=\((.*?)\)", text, re.DOTALL)
        assert m is not None, "ENGINE_SCRIPTS array not found in embed_mas_payload.sh"
        bundled = {tok.strip() for tok in m.group(1).split() if tok.strip()}
        assert bundled, "ENGINE_SCRIPTS array must not be empty"

        for name in sorted(bundled):
            assert (REPO_ROOT / name).is_file(), f"Missing bundled script: {name}"

        local_modules = {p.stem for p in REPO_ROOT.glob("*.py")}
        missing = []
        for name in sorted(bundled):
            source = (REPO_ROOT / name).read_text(encoding="utf-8")
            tree = ast.parse(source, filename=name)
            for node in ast.walk(tree):
                imported = set()
                if isinstance(node, ast.Import):
                    imported = {alias.name.split(".")[0] for alias in node.names}
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    imported = {node.module.split(".")[0]}
                for mod in imported & local_modules:
                    target = f"{mod}.py"
                    if target not in bundled:
                        missing.append((name, target))
        assert not missing, f"Local imports missing from ENGINE_SCRIPTS: {missing}"


class TestSinglePassAndEncodeResult:
    def test_encode_result_to_dict_and_apply_to(self):
        res = videocrunch.EncodeResult(
            filename="clip.mov",
            status="success",
            quality=65,
            ssim=0.985,
            saved_pct=42.0,
            saved_bytes=123456,
            duration=12.5,
        )
        d = res.to_dict()
        assert d["filename"] == "clip.mov"
        assert d["status"] == "success"
        assert d["quality"] == 65
        target = {}
        res.apply_to(target)
        assert target == d

    def test_prepare_encode_uses_single_pass_when_unpatched(self, tmp_path, monkeypatch):
        src = tmp_path / "clip.mov"
        src.write_bytes(b"\x00" * 4096)
        calls = []

        def fake_single_pass(path, info=None, stop_fn=None, bucket_len=5.0):
            calls.append((path, bucket_len))
            profile = bitrate.BitrateProfile(
                filepath=str(path),
                avg_bitrate_kbps=10000.0,
                max_bitrate_kbps=15000.0,
                min_bitrate_kbps=6000.0,
                bitrate_variance=1000.0,
            )
            return profile, {0: 100000, 1: 200000}

        monkeypatch.setattr(videocrunch, "get_video_info", lambda _p: {
            "width": 1920,
            "height": 1080,
            "duration": 20.0,
            "bitrate": 10_000_000,
            "codec": "h264",
            "fps": 30.0,
        })
        monkeypatch.setattr(videocrunch, "probe_stream_inventory", lambda _p: [
            {"index": 0, "codec_type": "video", "codec_name": "h264"},
        ])
        monkeypatch.setattr(videocrunch, "available_decoders", lambda: {"h264"})
        monkeypatch.setattr(videocrunch, "scan_bitrate_and_hotspots", fake_single_pass)

        profile = videocrunch.select_profile("videotoolbox", "hevc", "balanced")
        plan = videocrunch.prepare_encode(src, profile, copy_audio=True, audio_mode="standard", force=True)
        assert plan is not None
        assert len(calls) == 1
        assert plan.maxrate_kbps is not None

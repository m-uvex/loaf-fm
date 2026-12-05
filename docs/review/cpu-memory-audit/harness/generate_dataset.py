#!/usr/bin/env python3
"""Phase 0 synthetic dataset generator for Loaf-FM CPU & memory audit.

Creates realistic media-heavy directories (Pictures, Videos, Downloads, Documents, Desktop)
in an isolated scratch directory without touching any real user files.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import os
import shutil
import struct
import subprocess
import sys
import zlib
from pathlib import Path


def run(cmd: list[str], check: bool = True) -> subprocess.CompletedProcess:
    return subprocess.run(
        cmd,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.PIPE,
        text=True,
        check=check,
    )


def make_jpeg(path: Path, width: int, height: int, seed: int, quality: int = 85) -> None:
    # Fast colorful procedural JPEG via ffmpeg mjpeg
    vf = f"geq=r='mod(X+{seed}*17,256)':g='mod(Y+{seed}*31,256)':b='mod(X+Y+{seed}*13,256)'"
    # For very large images (>2500px), generate smaller noise/pattern and upscale fast with magick or ffmpeg scale
    if width * height > 4_000_000:
        cmd = [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"testsrc2=s=1000x750:d=0.04:r=25",
            "-vf", f"hue=h={seed * 37 % 360},scale={width}:{height}:flags=fast_bilinear",
            "-frames:v", "1", "-q:v", str(max(2, min(31, (100 - quality) // 3 + 2))),
            str(path),
        ]
    else:
        cmd = [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"testsrc2=s={width}x{height}:d=0.04:r=25",
            "-vf", f"hue=h={seed * 37 % 360}",
            "-frames:v", "1", "-q:v", str(max(2, min(31, (100 - quality) // 3 + 2))),
            str(path),
        ]
    run(cmd)


def make_png(path: Path, width: int, height: int, seed: int) -> None:
    if width * height > 4_000_000:
        cmd = [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", "testsrc2=s=1000x750:d=0.04:r=25",
            "-vf", f"hue=h={seed * 53 % 360},scale={width}:{height}:flags=fast_bilinear",
            "-frames:v", "1", "-compression_level", "1",
            str(path),
        ]
    else:
        cmd = [
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-f", "lavfi", "-i", f"testsrc2=s={width}x{height}:d=0.04:r=25",
            "-vf", f"hue=h={seed * 53 % 360}",
            "-frames:v", "1", "-compression_level", "1",
            str(path),
        ]
    run(cmd)


def make_webp(path: Path, width: int, height: int, seed: int) -> None:
    cmd = [
        "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
        "-f", "lavfi", "-i", f"testsrc2=s={width}x{height}:d=0.04:r=25",
        "-vf", f"hue=h={seed * 41 % 360}",
        "-frames:v", "1", "-c:v", "libwebp", "-quality", "75",
        str(path),
    ]
    run(cmd)


def build_pictures(root: Path, quick: bool = False) -> None:
    pics = root / "Pictures"
    pics.mkdir(parents=True, exist_ok=True)
    sub_camera = pics / "CameraRoll"
    sub_screens = pics / "Screenshots"
    sub_camera.mkdir(exist_ok=True)
    sub_screens.mkdir(exist_ok=True)

    templates = root / "_templates"
    templates.mkdir(exist_ok=True)

    # Build diverse master templates in parallel
    jobs: list[tuple[str, Path, int, int, int]] = []
    # 12 medium JPEG templates (1920x1080 to 4000x3000)
    jpeg_specs = [
        (1920, 1080), (2560, 1440), (3000, 2000), (4000, 3000),
        (2048, 1536), (3200, 2400), (1600, 1200), (3840, 2160),
    ]
    for idx, (w, h) in enumerate(jpeg_specs):
        jobs.append(("jpg", templates / f"med_{idx}.jpg", w, h, idx + 1))

    # 24 MP (6000x4000) and 48 MP (8000x6000) JPEGs
    for idx in range(3):
        jobs.append(("jpg", templates / f"mp24_{idx}.jpg", 6000, 4000, 100 + idx))
    for idx in range(2):
        jobs.append(("jpg", templates / f"mp48_{idx}.jpg", 8000, 6000, 200 + idx))

    # PNG screenshots (1920x1080, 3840x2160) and huge 24 MP PNG
    for idx in range(4):
        jobs.append(("png", templates / f"scr_1080_{idx}.png", 1920, 1080, 300 + idx))
    for idx in range(2):
        jobs.append(("png", templates / f"scr_4k_{idx}.png", 3840, 2160, 310 + idx))
    jobs.append(("png", templates / "huge_24mp.png", 6000, 4000, 350))
    # 12 MP PNG (4000x3000 = 48 MB RGBA, just under 64 MB allocation limit!)
    jobs.append(("png", templates / "large_12mp.png", 4000, 3000, 351))

    # WebP templates
    for idx in range(4):
        jobs.append(("webp", templates / f"web_{idx}.webp", 1920, 1080, 400 + idx))
    jobs.append(("webp", templates / "web_4k.webp", 3840, 2160, 410))

    def _run_job(item: tuple[str, Path, int, int, int]) -> None:
        kind, p, w, h, seed = item
        if p.exists():
            return
        if kind == "jpg":
            make_jpeg(p, w, h, seed)
        elif kind == "png":
            make_png(p, w, h, seed)
        else:
            make_webp(p, w, h, seed)

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        list(ex.map(_run_job, jobs))

    # Populate Pictures/ (~1,200 images in full mode, ~250 in quick mode)
    n_med_jpg = 150 if quick else 700
    n_mp24_jpg = 6 if quick else 20
    n_mp48_jpg = 3 if quick else 8
    n_png_scr = 40 if quick else 220
    n_png_4k = 8 if quick else 30
    n_png_12mp = 4 if quick else 16
    n_png_24mp = 2 if quick else 6
    n_webp = 40 if quick else 200

    for i in range(n_med_jpg):
        src = templates / f"med_{i % len(jpeg_specs)}.jpg"
        dst = (pics if i < n_med_jpg // 2 else sub_camera) / f"IMG_{i:05d}.jpg"
        shutil.copyfile(src, dst)

    for i in range(n_mp24_jpg):
        shutil.copyfile(templates / f"mp24_{i % 3}.jpg", pics / f"PHOTO_24MP_{i:03d}.jpg")

    for i in range(n_mp48_jpg):
        shutil.copyfile(templates / f"mp48_{i % 2}.jpg", pics / f"PHOTO_48MP_{i:03d}.jpg")

    for i in range(n_png_scr):
        dst = (pics if i < n_png_scr // 2 else sub_screens) / f"Screenshot_{i:04d}.png"
        shutil.copyfile(templates / f"scr_1080_{i % 4}.png", dst)

    for i in range(n_png_4k):
        shutil.copyfile(templates / f"scr_4k_{i % 2}.png", pics / f"Screenshot_4K_{i:03d}.png")

    for i in range(n_png_12mp):
        shutil.copyfile(templates / "large_12mp.png", pics / f"Render_12MP_{i:03d}.png")

    for i in range(n_png_24mp):
        shutil.copyfile(templates / "huge_24mp.png", pics / f"Render_24MP_{i:03d}.png")

    for i in range(n_webp):
        src = templates / ("web_4k.webp" if i % 10 == 0 else f"web_{i % 4}.webp")
        shutil.copyfile(src, pics / f"WebImage_{i:04d}.webp")

    # EXIF-rotated JPEGs (orientations 3, 6, 8) using magick
    for orient_name, orient_val in [("rot180", "BottomRight"), ("rot90cw", "RightTop"), ("rot270cw", "LeftBottom")]:
        out = pics / f"EXIF_{orient_name}.jpg"
        run(["magick", str(templates / "med_0.jpg"), "-orient", orient_val, str(out)])

    # Corrupt images
    (pics / "corrupt_empty.jpg").write_bytes(b"")
    (pics / "corrupt_truncated.jpg").write_bytes(b"\xff\xd8\xff\xe0\x00\x10JFIF\x00\x01\x01\x00\x00\x01")
    (pics / "corrupt_bad.png").write_bytes(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDRGARBAGE")


def build_videos(root: Path, quick: bool = False) -> None:
    vids = root / "Videos"
    vids.mkdir(parents=True, exist_ok=True)
    audio = vids / "Audio"
    audio.mkdir(exist_ok=True)
    templates = root / "_templates"
    templates.mkdir(exist_ok=True)

    # Cover art image for audio / video attached_pic
    cover = templates / "cover.jpg"
    if not cover.exists():
        make_jpeg(cover, 600, 600, 777)

    vid_jobs: list[tuple[Path, list[str]]] = [
        (
            templates / "h264_720p.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=1280x720:d=5:r=24",
             "-f", "lavfi", "-i", "sine=frequency=440:duration=5",
             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
             "-c:a", "aac", "-shortest", str(templates / "h264_720p.mp4")],
        ),
        (
            templates / "h264_1080p.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=1920x1080:d=4:r=24",
             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
             str(templates / "h264_1080p.mp4")],
        ),
        (
            templates / "hevc_1080p.mkv",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=1280x720:d=4:r=24",
             "-c:v", "libx265", "-preset", "ultrafast", "-x265-params", "log-level=error",
             "-pix_fmt", "yuv420p", str(templates / "hevc_1080p.mkv")],
        ),
        (
            templates / "vp9_720p.webm",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=960x540:d=4:r=24",
             "-c:v", "libvpx-vp9", "-deadline", "realtime", "-cpu-used", "8",
             "-pix_fmt", "yuv420p", str(templates / "vp9_720p.webm")],
        ),
        (
            templates / "av1_720p.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=640x360:d=3:r=24",
             "-c:v", "libsvtav1", "-preset", "12", "-pix_fmt", "yuv420p",
             str(templates / "av1_720p.mp4")],
        ),
        (
            templates / "portrait_1080x1920.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=720x1280:d=4:r=24",
             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
             str(templates / "portrait_1080x1920.mp4")],
        ),
        (
            templates / "sar_anamorphic.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=720x480:d=4:r=24",
             "-vf", "setsar=4/3", "-c:v", "libx264", "-preset", "ultrafast",
             "-pix_fmt", "yuv420p", str(templates / "sar_anamorphic.mp4")],
        ),
        (
            templates / "black_intro.mp4",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "color=c=black:s=1280x720:d=2.5:r=24",
             "-f", "lavfi", "-i", "testsrc2=s=1280x720:d=3.5:r=24",
             "-filter_complex", "[0:v][1:v]concat=n=2:v=1:a=0[v]", "-map", "[v]",
             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
             str(templates / "black_intro.mp4")],
        ),
        (
            templates / "hdr_10bit.mkv",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "testsrc2=s=1280x720:d=3:r=24",
             "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p10le",
             str(templates / "hdr_10bit.mkv")],
        ),
        (
            templates / "audio_cover.mp3",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "sine=frequency=440:duration=3",
             "-i", str(cover), "-map", "0:a", "-map", "1:v",
             "-c:a", "libmp3lame", "-c:v", "mjpeg", "-disposition:v:0", "attached_pic",
             "-id3v2_version", "3", str(templates / "audio_cover.mp3")],
        ),
        (
            templates / "audio_cover.flac",
            ["ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
             "-f", "lavfi", "-i", "sine=frequency=523:duration=3",
             "-i", str(cover), "-map", "0:a", "-map", "1:v",
             "-c:a", "flac", "-c:v", "mjpeg", "-disposition:v:0", "attached_pic",
             str(templates / "audio_cover.flac")],
        ),
    ]

    def _run_vid(item: tuple[Path, list[str]]) -> None:
        out, cmd = item
        if not out.exists():
            run(cmd)

    with concurrent.futures.ThreadPoolExecutor(max_workers=4) as ex:
        list(ex.map(_run_vid, vid_jobs))

    # Rotated display-matrix clips (90, 180, 270) via stream copy + metadata rotate
    for angle in (90, 180, 270):
        rot = templates / f"rotated_{angle}.mp4"
        if not rot.exists():
            run([
                "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
                "-display_rotation", str(angle),
                "-i", str(templates / "h264_720p.mp4"),
                "-c", "copy", str(rot),
            ])

    # Large MP4 (~80 MB) using fast stream-loop copy of h264_1080p
    large_mp4 = templates / "large_clip.mp4"
    if not large_mp4.exists():
        run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-stream_loop", "40", "-i", str(templates / "h264_1080p.mp4"),
            "-c", "copy", str(large_mp4),
        ])

    # Video with attached_pic cover art
    vid_cover = templates / "video_with_cover.mp4"
    if not vid_cover.exists():
        run([
            "ffmpeg", "-y", "-hide_banner", "-loglevel", "error",
            "-i", str(templates / "h264_720p.mp4"), "-i", str(cover),
            "-map", "0:v", "-map", "0:a", "-map", "1:v",
            "-c:v:0", "copy", "-c:a", "copy", "-c:v:1", "mjpeg",
            "-disposition:v:1", "attached_pic", str(vid_cover),
        ])

    # Copy into Videos/
    n_h264 = 15 if quick else 45
    n_hevc = 6 if quick else 18
    n_vp9 = 6 if quick else 15
    n_av1 = 3 if quick else 8
    for i in range(n_h264):
        src = templates / ("h264_1080p.mp4" if i % 3 == 0 else "h264_720p.mp4")
        shutil.copyfile(src, vids / f"clip_h264_{i:03d}.mp4")
    for i in range(n_hevc):
        shutil.copyfile(templates / "hevc_1080p.mkv", vids / f"clip_hevc_{i:03d}.mkv")
    for i in range(n_vp9):
        shutil.copyfile(templates / "vp9_720p.webm", vids / f"clip_vp9_{i:03d}.webm")
    for i in range(n_av1):
        shutil.copyfile(templates / "av1_720p.mp4", vids / f"clip_av1_{i:03d}.mp4")

    for angle in (90, 180, 270):
        for i in range(2):
            shutil.copyfile(templates / f"rotated_{angle}.mp4", vids / f"rotated_{angle}_{i}.mp4")
    for i in range(3):
        shutil.copyfile(templates / "portrait_1080x1920.mp4", vids / f"portrait_{i}.mp4")
        shutil.copyfile(templates / "sar_anamorphic.mp4", vids / f"sar_{i}.mp4")
        shutil.copyfile(templates / "black_intro.mp4", vids / f"black_intro_{i}.mp4")
    shutil.copyfile(templates / "hdr_10bit.mkv", vids / "hdr_10bit_0.mkv")
    shutil.copyfile(templates / "video_with_cover.mp4", vids / "movie_cover_0.mp4")
    shutil.copyfile(large_mp4, vids / "large_feature_0.mp4")
    shutil.copyfile(large_mp4, vids / "large_feature_1.mp4")

    for i in range(5):
        shutil.copyfile(templates / "audio_cover.mp3", audio / f"track_{i:02d}.mp3")
        shutil.copyfile(templates / "audio_cover.flac", audio / f"lossless_{i:02d}.flac")

    # Corrupt videos
    (vids / "corrupt_empty.mp4").write_bytes(b"")
    (vids / "corrupt_truncated.mp4").write_bytes(b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isomGARBAGE")
    (vids / "corrupt_random.mkv").write_bytes(b"\x1a\x45\xdf\xa3" + os.urandom(4096))


def write_simple_pdf(path: Path, pages: int, title: str, jpeg_bytes: bytes | None = None, img_w: int = 0, img_h: int = 0) -> None:
    """Minimal spec-compliant PDF 1.4 writer (vector text or scanned JPEG pages)."""
    objects: list[bytes] = []

    def add_obj(body: bytes) -> int:
        objects.append(body)
        return len(objects)

    # Reserve 1=Catalog, 2=Pages
    add_obj(b"")
    add_obj(b"")
    font_id = add_obj(b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>")

    img_id = 0
    if jpeg_bytes is not None:
        img_dict = (
            f"<< /Type /XObject /Subtype /Image /Width {img_w} /Height {img_h} "
            f"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {len(jpeg_bytes)} >>\nstream\n"
        ).encode("ascii") + jpeg_bytes + b"\nendstream"
        img_id = add_obj(img_dict)

    page_ids: list[int] = []
    for p in range(pages):
        if jpeg_bytes is not None:
            stream = b"q 595 0 0 842 0 0 cm /Im0 Do Q\n"
            res = f"<< /XObject << /Im0 {img_id} 0 R >> >>"
        else:
            lines = [
                "0.95 0.96 0.99 rg 0 0 595 842 re f",
                "0.12 0.25 0.55 rg 40 740 515 60 re f",
                f"1 1 1 rg BT /F1 22 Tf 56 762 Td ({title} - Page {p + 1}/{pages}) Tj ET",
                "0.1 0.1 0.1 rg",
            ]
            for row in range(28):
                y = 700 - row * 22
                lines.append(
                    f"BT /F1 11 Tf 48 {y} Td (Line {row + 1:02d}: Synthetic benchmark document content for Loaf-FM PDF rendering audit.) Tj ET"
                )
            stream = ("\n".join(lines) + "\n").encode("ascii")
            res = f"<< /Font << /F1 {font_id} 0 R >> >>"

        compressed = zlib.compress(stream, level=1)
        content_id = add_obj(
            f"<< /Length {len(compressed)} /Filter /FlateDecode >>\nstream\n".encode("ascii")
            + compressed
            + b"\nendstream"
        )
        page_id = add_obj(
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources {res} /Contents {content_id} 0 R >>".encode("ascii")
        )
        page_ids.append(page_id)

    kids = " ".join(f"{pid} 0 R" for pid in page_ids)
    objects[0] = b"<< /Type /Catalog /Pages 2 0 R >>"
    objects[1] = f"<< /Type /Pages /Kids [ {kids} ] /Count {len(page_ids)} >>".encode("ascii")

    out = bytearray(b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
    offsets: list[int] = [0]
    for idx, body in enumerate(objects, start=1):
        offsets.append(len(out))
        out.extend(f"{idx} 0 obj\n".encode("ascii"))
        out.extend(body)
        out.extend(b"\nendobj\n")

    xref_pos = len(out)
    out.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode("ascii"))
    for off in offsets[1:]:
        out.extend(f"{off:010d} 00000 n \n".encode("ascii"))
    out.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n".encode("ascii")
    )
    path.write_bytes(out)


def build_pdfs(root: Path, quick: bool = False) -> None:
    pdfs = root / "Documents" / "PDFs"
    pdfs.mkdir(parents=True, exist_ok=True)
    templates = root / "_templates"
    templates.mkdir(exist_ok=True)

    # Scanned high-res JPEG page (2480x3508 ~300 DPI A4)
    scan_jpg = templates / "scan_300dpi.jpg"
    if not scan_jpg.exists():
        make_jpeg(scan_jpg, 2480, 3508, 901, quality=80)
    scan_bytes = scan_jpg.read_bytes()

    small_tpl = templates / "small.pdf"
    large_tpl = templates / "large_60p.pdf"
    scanned_tpl = templates / "scanned_300dpi.pdf"
    write_simple_pdf(small_tpl, 2, "Small Report")
    write_simple_pdf(large_tpl, 60, "Large Manual")
    write_simple_pdf(scanned_tpl, 4, "Scanned Doc", jpeg_bytes=scan_bytes, img_w=2480, img_h=3508)

    n_small = 15 if quick else 45
    n_large = 6 if quick else 15
    n_scanned = 8 if quick else 20
    for i in range(n_small):
        shutil.copyfile(small_tpl, pdfs / f"small_doc_{i:03d}.pdf")
    for i in range(n_large):
        shutil.copyfile(large_tpl, pdfs / f"large_manual_{i:03d}.pdf")
    for i in range(n_scanned):
        shutil.copyfile(scanned_tpl, pdfs / f"scanned_page_{i:03d}.pdf")

    # Encrypted AES-256 PDFs (user password required -> should fail cleanly without prompt)
    for i in range(5):
        enc = pdfs / f"encrypted_{i:02d}.pdf"
        run(["qpdf", "--encrypt", "secretuser", "secretowner", "256", "--", str(small_tpl), str(enc)])

    # Corrupt / malformed / pathological PDFs
    (pdfs / "corrupt_empty.pdf").write_bytes(b"")
    (pdfs / "corrupt_truncated.pdf").write_bytes(small_tpl.read_bytes()[:200])
    (pdfs / "corrupt_garbage.pdf").write_bytes(b"%PDF-1.7\n" + os.urandom(2048))
    # Cyclic object reference PDF
    (pdfs / "malicious_cycle.pdf").write_bytes(
        b"%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n"
        b"2 0 obj << /Type /Pages /Kids [ 2 0 R ] /Count 1 >> endobj\n"
        b"trailer << /Root 1 0 R >>\n%%EOF\n"
    )
    # Huge MediaBox pathological PDF (1,000,000 x 1,000,000 pt)
    (pdfs / "malicious_huge_box.pdf").write_bytes(
        b"%PDF-1.4\n1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj\n"
        b"2 0 obj << /Type /Pages /Kids [ 3 0 R ] /Count 1 >> endobj\n"
        b"3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 1000000 1000000] >> endobj\n"
        b"xref\n0 4\n0000000000 65535 f \n0000000009 00000 n \n0000000058 00000 n \n0000000115 00000 n \n"
        b"trailer << /Size 4 /Root 1 0 R >>\nstartxref\n196\n%%EOF\n"
    )


def build_downloads(root: Path, quick: bool = False) -> None:
    dl = root / "Downloads"
    dl.mkdir(parents=True, exist_ok=True)
    templates = root / "_templates"

    # Mixed media in Downloads (mirrors real ~/Downloads)
    n_mix = 40 if quick else 160
    for i in range(n_mix):
        shutil.copyfile(templates / f"med_{i % 8}.jpg", dl / f"download_img_{i:03d}.jpg")
    for i in range(10 if quick else 30):
        shutil.copyfile(templates / f"scr_1080_{i % 4}.png", dl / f"download_shot_{i:03d}.png")
    for i in range(6 if quick else 20):
        shutil.copyfile(templates / "h264_720p.mp4", dl / f"download_vid_{i:02d}.mp4")
    for i in range(6 if quick else 20):
        shutil.copyfile(templates / "small.pdf", dl / f"invoice_{i:02d}.pdf")

    # Archives (.zip, .tar.gz, .7z)
    arc_stage = templates / "arc_stage"
    arc_stage.mkdir(exist_ok=True)
    for j in range(50):
        (arc_stage / f"entry_{j:03d}.txt").write_text(f"Archive member {j}\n" * 20)
    subprocess.run(["zip", "-q", "-r", str(dl / "bundle_01.zip"), "."], cwd=arc_stage, check=True)
    for k in range(2, 5):
        shutil.copyfile(dl / "bundle_01.zip", dl / f"bundle_{k:02d}.zip")
    subprocess.run(["tar", "-czf", str(dl / "source_archive.tar.gz"), "."], cwd=arc_stage, check=True)
    subprocess.run(["7z", "a", "-bso0", "-bsp0", str(dl / "pack.7z"), "."], cwd=arc_stage, check=True)

    # Large sparse ISOs (4 GiB apparent, 0 blocks on disk)
    for name in ("nixos-26.05-x86_64.iso", "fedora-workstation.iso", "archlinux-2026.iso"):
        iso = dl / name
        with open(iso, "wb") as f:
            f.truncate(4 * 1024 * 1024 * 1024)

    # Installers & odd / Unicode / long filenames
    for name in (
        "App-1.2.3-x86_64.AppImage",
        "package_1.0_amd64.deb",
        "tool-2.0.x86_64.rpm",
        "file with spaces & 'quotes' (copy) [1].txt",
        "日本語_файл_🚀_emoji.txt",
        "a" * 180 + ".txt",
        "leading.dot.check.txt",
        ".hidden_download_file",
    ):
        (dl / name).write_text("Synthetic download file\n")


def build_documents_and_desktop(root: Path, quick: bool = False) -> None:
    docs = root / "Documents"
    desk = root / "Desktop"
    docs.mkdir(parents=True, exist_ok=True)
    desk.mkdir(parents=True, exist_ok=True)

    # Desktop: 120 small files + explicit 1k-entry and 10k-entry subfolders for Phase 1 recursion cost tests
    for i in range(120):
        (desk / f"note_{i:03d}.md").write_text(f"# Note {i}\nContent for desktop item {i}\n")

    sub_1k = desk / "subtree_1k"
    sub_1k.mkdir(exist_ok=True)
    for d in range(10):
        dd = sub_1k / f"dir_{d:02d}"
        dd.mkdir(exist_ok=True)
        for f in range(100):
            (dd / f"f_{f:03d}.txt").write_bytes(b"x" * 128)

    sub_10k = desk / "subtree_10k"
    sub_10k.mkdir(exist_ok=True)
    for d in range(50):
        dd = sub_10k / f"dir_{d:02d}"
        dd.mkdir(exist_ok=True)
        for f in range(200):
            (dd / f"f_{f:03d}.txt").write_bytes(b"x" * 128)

    # Documents/deep-tree (12 levels deep)
    cur = docs / "deep-tree"
    for level in range(12):
        cur = cur / f"level_{level:02d}"
        cur.mkdir(parents=True, exist_ok=True)
        for j in range(5):
            (cur / f"file_l{level:02d}_{j}.txt").write_text(f"Level {level} file {j}\n")

    # Documents/many-subfolders (2,000 subfolders x 2 files)
    n_sub = 400 if quick else 2000
    many = docs / "many-subfolders"
    many.mkdir(exist_ok=True)
    for i in range(n_sub):
        sd = many / f"sub_{i:04d}"
        sd.mkdir(exist_ok=True)
        (sd / "a.txt").write_bytes(b"a" * 64)
        (sd / "b.txt").write_bytes(b"b" * 64)

    # Documents/symlink-loops
    loops = docs / "symlink-loops"
    loops.mkdir(exist_ok=True)
    (loops / "real_file.txt").write_text("hello\n")
    self_link = loops / "self_loop"
    if not self_link.is_symlink():
        os.symlink(".", self_link)
    dir_a = loops / "dir_a"
    dir_b = loops / "dir_b"
    dir_a.mkdir(exist_ok=True)
    dir_b.mkdir(exist_ok=True)
    if not (dir_a / "to_b").is_symlink():
        os.symlink("../dir_b", dir_a / "to_b")
    if not (dir_b / "to_a").is_symlink():
        os.symlink("../dir_a", dir_b / "to_a")
    if not (loops / "broken_link").is_symlink():
        os.symlink("/nonexistent/target/path", loops / "broken_link")

    # Documents/hundred-k (100,000 files; 20,000 in quick mode)
    n_big = 20_000 if quick else 100_000
    big = docs / "hundred-k"
    big.mkdir(exist_ok=True)
    existing = len(os.listdir(big))
    if existing < n_big:
        for i in range(existing, n_big):
            fd = os.open(big / f"item_{i:06d}.txt", os.O_CREAT | os.O_WRONLY, 0o644)
            os.close(fd)


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate synthetic media-heavy dataset for Loaf-FM audit")
    parser.add_argument("output_dir", type=Path, help="Target dataset root directory")
    parser.add_argument("--quick", action="store_true", help="Generate smaller quick-test dataset")
    args = parser.parse_args()

    root: Path = args.output_dir.resolve()
    root.mkdir(parents=True, exist_ok=True)
    print(f"[dataset] Generating dataset in {root} (quick={args.quick})", flush=True)
    build_pictures(root, quick=args.quick)
    print("[dataset] Pictures complete", flush=True)
    build_videos(root, quick=args.quick)
    print("[dataset] Videos & Audio complete", flush=True)
    build_pdfs(root, quick=args.quick)
    print("[dataset] PDFs complete", flush=True)
    build_downloads(root, quick=args.quick)
    print("[dataset] Downloads complete", flush=True)
    build_documents_and_desktop(root, quick=args.quick)
    print("[dataset] Documents & Desktop complete", flush=True)

    # Clean up temporary templates dir so dataset root only has realistic user folders
    shutil.rmtree(root / "_templates", ignore_errors=True)
    print("[dataset] Done.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

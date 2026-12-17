#!/usr/bin/env python3
"""Convert ordered piano-score images with the app's offline recognizer.

Pages must be the same piece in reading order. The reader accepts six pages
at a time; longer pieces are recognized in batches and joined. When homr
splits one piano system into extra single-staff parts, the library folds
those notes back into the piano grand staff before this script sees them.
"""

import argparse
import re
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

from PIL import Image, ImageOps

ROOT = Path(__file__).resolve().parents[1]
LIB_DIR = ROOT / "OfflineRecognition"
LIBRARY = LIB_DIR / "Build/release/libpiano_offline_omr.a"
READER_SOURCE = ROOT / "Scripts/omr_read.c"
READER = LIB_DIR / "Build/release/omr_read"
MODELS = ROOT / "PianoCompanion/OfflineModels"
TRANSCRIBED = ROOT / "PianoCompanion/ExamScores/Transcribed"
MAX_SIDE = 1500
CHUNK = 6


def measure_blocks(xml):
    found = []
    index = 0
    while True:
        start = xml.find("<measure", index)
        if start < 0:
            return found
        tag_end = xml.find(">", start)
        if tag_end < 0:
            fail("A recognized score has an unfinished measure tag.")
        if xml[tag_end - 1] == "/":
            found.append(xml[start:tag_end + 1])
            index = tag_end + 1
            continue
        close = xml.find("</measure>", tag_end)
        if close < 0:
            fail("A recognized score has an unfinished measure.")
        found.append(xml[start:close + len("</measure>")])
        index = close + len("</measure>")


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def run(command, **kwargs):
    completed = subprocess.run(command, text=True, **kwargs)
    if completed.returncode != 0:
        detail = (completed.stderr or completed.stdout or "").strip()
        fail(detail or "command failed: %s" % " ".join(command))
    return completed


def ensure_models():
    missing = [name for name in ("segnet.onnx", "encoder.onnx", "decoder.onnx") if not (MODELS / name).is_file()]
    if missing:
        fail("Offline models are missing. Run: bash Scripts/prepare-offline-recognition.sh")


def ensure_library():
    sources = [LIB_DIR / "src/lib.rs", LIB_DIR / "src/fold.rs", LIB_DIR / "src/marks.rs", LIB_DIR / "Cargo.toml"]
    newest = max(path.stat().st_mtime for path in sources)
    if LIBRARY.is_file() and LIBRARY.stat().st_mtime >= newest:
        return
    print("Building the offline recognizer for this Mac...", file=sys.stderr)
    run([
        "cargo", "+1.98.0", "build", "--manifest-path", str(LIB_DIR / "Cargo.toml"),
        "--target-dir", str(LIB_DIR / "Build"), "--release",
    ])
    if not LIBRARY.is_file():
        fail("The offline recognizer did not produce %s" % LIBRARY)


def ensure_reader():
    if READER.is_file() and READER.stat().st_mtime >= max(READER_SOURCE.stat().st_mtime, LIBRARY.stat().st_mtime):
        return
    READER.parent.mkdir(parents=True, exist_ok=True)
    run([
        "clang", "-O2", "-o", str(READER), str(READER_SOURCE), str(LIBRARY),
        "-framework", "CoreFoundation", "-framework", "Security", "-lc++",
    ])


def load_page(path):
    try:
        return ImageOps.exif_transpose(Image.open(path))
    except Exception:
        with tempfile.TemporaryDirectory(prefix="score-page-") as temp:
            converted = Path(temp) / "page.png"
            run(["sips", "-s", "format", "png", str(path), "--out", str(converted)], stdout=subprocess.DEVNULL)
            return Image.open(converted).convert("RGBA")


def write_rgba(image, dest):
    image = image.convert("RGBA")
    image.thumbnail((MAX_SIDE, MAX_SIDE), Image.Resampling.LANCZOS)
    paper = Image.new("RGBA", image.size, (255, 255, 255, 255))
    paper.alpha_composite(image)
    width, height = paper.size
    if not (1 <= width <= 2500 and 1 <= height <= 2500):
        fail("A page is outside the recognizer's 1...2500 pixel limit after scaling.")
    dest.write_bytes(width.to_bytes(4, "little") + height.to_bytes(4, "little") + paper.tobytes())


def recognize(pages):
    chunks = []
    for start in range(0, len(pages), CHUNK):
        batch = pages[start:start + CHUNK]
        completed = subprocess.run([str(READER), str(MODELS), *[str(path) for path in batch]], capture_output=True, text=True)
        if completed.returncode != 0 or "<score-partwise" not in completed.stdout:
            detail = (completed.stderr or completed.stdout).strip().splitlines()
            fail(detail[-1] if detail else "The offline reader could not transcribe these pages.")
        chunks.append(completed.stdout)
        print("Recognized pages %d-%d" % (start + 1, start + len(batch)), file=sys.stderr)
    return merge(chunks)


def merge(chunks):
    head = None
    tail = None
    body = []
    number = 0
    for index, xml in enumerate(chunks):
        bars = measure_blocks(xml)
        if not bars:
            fail("A recognized page has no measures.")
        if index == 0:
            head = xml[:xml.find(bars[0])]
            tail = xml[xml.rfind("</measure>") + len("</measure>"):]
        for offset, bar in enumerate(bars):
            number += 1
            bar = re.sub(
                r'(<measure\b[^>]*\bnumber=")[^"]*"',
                lambda match, number=number: '%s%d"' % (match.group(1), number),
                bar,
                count=1,
            )
            if index > 0 and offset == 0 and "<print" not in bar:
                end = bar.find(">") + 1
                bar = bar[:end] + '<print new-system="yes"/>' + bar[end:]
            body.append(bar)
    return head + "\n".join(body) + tail


def stamp(xml, title, source):
    if title:
        escaped = title.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        updated, count = re.subn(r"<work-title\s*/>", "<work-title>%s</work-title>" % escaped, xml, count=1)
        if count == 0:
            updated, count = re.subn(r"<work-title>\s*</work-title>", "<work-title>%s</work-title>" % escaped, xml, count=1)
        if count == 0 and "<work-title>" not in updated:
            updated = re.sub(
                r"(<score-partwise\b[^>]*>)",
                r'\1<work><work-title>%s</work-title></work>' % escaped,
                updated,
                count=1,
            )
        xml = updated
    if source and "<source>" not in xml:
        escaped = source.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
        if "</identification>" in xml:
            xml = xml.replace("</identification>", "<source>%s</source></identification>" % escaped, 1)
        else:
            xml = xml.replace("</work>", "</work><identification><source>%s</source></identification>" % escaped, 1)
    return xml


def validate(xml):
    data = xml.encode("utf-8")
    if len(data) > 5_000_000:
        fail("The MusicXML result is larger than 5 MB.")
    root = ET.fromstring(data)
    local = lambda tag: tag.rsplit("}", 1)[-1]
    if local(root.tag) != "score-partwise":
        fail("The recognizer did not return partwise MusicXML.")
    parts = [node for node in root if local(node.tag) == "part"]
    pitches = sum(1 for node in root.iter() if local(node.tag) == "pitch")
    staves = [int(node.text) for node in root.iter() if local(node.tag) == "staves" and node.text and node.text.isdigit()]
    if len(parts) != 1 or pitches == 0 or any(value > 2 for value in staves):
        fail("The result needs one piano part, at most two staves, and playable notes.")
    return len(measure_blocks(xml))


def main():
    parser = argparse.ArgumentParser(description="Convert piano score images with the offline recognizer.")
    parser.add_argument("images", nargs="+", type=Path, help="pages of one piece, in reading order")
    parser.add_argument("-o", "--output", type=Path, help="MusicXML file to write")
    parser.add_argument("--title", help="work title stored in the MusicXML")
    parser.add_argument("--source", help="source URL or note stored in the MusicXML")
    parser.add_argument("--bundle-id", help="also save ExamScores/Transcribed/<id>.musicxml for the app")
    parser.add_argument("--expected-measures", type=int, help="fail when the measure count differs")
    args = parser.parse_args()
    if args.output is None and not args.bundle_id:
        if len(args.images) == 1:
            args.output = args.images[0].with_suffix(".musicxml")
        else:
            fail("Pass -o when providing more than one image.")
    destinations = []
    if args.output:
        destinations.append(args.output)
    if args.bundle_id:
        if not re.fullmatch(r"[A-Za-z0-9._-]+", args.bundle_id):
            fail("--bundle-id must be a file name such as ccm-7-a1.")
        destinations.append(TRANSCRIBED / ("%s.musicxml" % args.bundle_id))
    for path in destinations:
        if path.exists():
            fail("Output already exists at %s" % path)
    for image in args.images:
        if not image.is_file():
            fail("Could not read image %s" % image)

    ensure_models()
    ensure_library()
    ensure_reader()
    with tempfile.TemporaryDirectory(prefix="offline-score-") as temp:
        folder = Path(temp)
        rgba = []
        for index, image in enumerate(args.images, start=1):
            dest = folder / ("page-%02d.rgba" % index)
            write_rgba(load_page(image), dest)
            rgba.append(dest)
        xml = stamp(recognize(rgba), args.title, args.source)
    measures = validate(xml)
    if args.expected_measures and measures != args.expected_measures:
        fail("Recognized %d measures, expected %d." % (measures, args.expected_measures))
    data = xml.encode("utf-8")
    for path in destinations:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        print("%s (%d pages, %d measures)" % (path, len(args.images), measures))


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""Download score-page images from a qinpu123 piece page, in reading order.

Pass a page URL or its numeric id. Images inside the article are saved as
page-01.png, page-02.png, and so on. Logos and other site images are skipped.
"""

import argparse
import re
import sys
import urllib.request
from pathlib import Path

PAGE_HOST = "qinpu123.com"
IMAGE_HOST = "img.qinpu123.com"
USER_AGENT = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"
MIN_BYTES = 1000
IMAGE_MAGIC = (b"\x89PNG", b"\xff\xd8\xff", b"RIFF", b"GIF8")

IMG_RE = re.compile(r"<img\b[^>]*?\bsrc\s*=\s*[\"']([^\"']+)[\"']", re.I)
TITLE_RE = re.compile(r"<h1[^>]*>(.*?)</h1>", re.I | re.S)
ID_RE = re.compile(r"^(?:https?://(?:www\.)?qinpu123\.com)?(?:/qiyue/gangqin/)?(\d+)(?:\.html)?/?$")


def fail(message):
    print(message, file=sys.stderr)
    raise SystemExit(1)


def page_url(value):
    match = ID_RE.match(value.strip())
    if not match:
        fail("Pass a qinpu123 piano page, such as https://www.qinpu123.com/qiyue/gangqin/598170.html")
    page_id = match.group(1)
    return page_id, "https://www.%s/qiyue/gangqin/%s.html" % (PAGE_HOST, page_id)


def fetch(url, referer=None):
    headers = {"User-Agent": USER_AGENT}
    if referer:
        headers["Referer"] = referer
    request = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(request, timeout=40) as response:
            return response.read()
    except Exception as error:
        fail("Could not download %s (%s)" % (url, error))


def article_html(html):
    start = html.find('class="article_content"')
    if start < 0:
        return html
    end = len(html)
    for marker in ('class="pagebar"', 'class="rights"'):
        found = html.find(marker, start)
        if found >= 0:
            end = min(end, found)
    return html[start:end]


def score_image_urls(html):
    found = []
    for raw in IMG_RE.findall(article_html(html)):
        url = raw.replace("&amp;", "&").strip()
        if url.startswith("//"):
            url = "https:" + url
        elif url.startswith("/"):
            url = "https://www.%s%s" % (PAGE_HOST, url)
        lowered = url.lower().split("?", 1)[0]
        if IMAGE_HOST not in lowered:
            continue
        if not lowered.endswith((".png", ".jpg", ".jpeg", ".webp", ".gif")):
            continue
        if any(skip in lowered for skip in ("logo", "icon", "avatar", "qrcode", "ewm")):
            continue
        if url not in found:
            found.append(url)
    return found


def page_title(html):
    match = TITLE_RE.search(html)
    if not match:
        return ""
    text = re.sub(r"<[^>]+>", "", match.group(1))
    return re.sub(r"\s+", " ", text).strip()


def looks_like_image(data):
    return len(data) >= MIN_BYTES and data.startswith(IMAGE_MAGIC)


def destination(folder, index, url):
    suffix = Path(url.split("?", 1)[0]).suffix.lower()
    if suffix not in {".png", ".jpg", ".jpeg", ".webp", ".gif"}:
        suffix = ".png"
    return folder / ("page-%02d%s" % (index, suffix))


def save_piece(page_id, url, folder, force):
    html = fetch(url).decode("utf-8", "replace")
    images = score_image_urls(html)
    if not images:
        fail("No score images found on %s" % url)
    folder.mkdir(parents=True, exist_ok=True)
    saved = []
    for index, image_url in enumerate(images, start=1):
        dest = destination(folder, index, image_url)
        if dest.is_file() and not force and looks_like_image(dest.read_bytes()):
            saved.append(dest)
            continue
        data = fetch(image_url, referer=url)
        if not looks_like_image(data):
            fail("Downloaded file is not a score image: %s" % image_url)
        temporary = dest.with_suffix(dest.suffix + ".part")
        temporary.write_bytes(data)
        temporary.replace(dest)
        saved.append(dest)
    title = page_title(html)
    print("%s %s" % (page_id, title), file=sys.stderr)
    print(url, file=sys.stderr)
    for path in saved:
        print(path)
    return saved


def main():
    parser = argparse.ArgumentParser(description="Download qinpu123 score images in reading order.")
    parser.add_argument("pages", nargs="+", help="qinpu123 piano page URL or numeric id")
    parser.add_argument("-o", "--output", type=Path, help="folder for the images")
    parser.add_argument("--force", action="store_true", help="download again even when the image is already saved")
    args = parser.parse_args()
    targets = [page_url(value) for value in args.pages]
    if args.output is None:
        parent = Path.cwd()
    else:
        parent = args.output
    for page_id, url in targets:
        folder = parent if len(targets) == 1 else parent / page_id
        save_piece(page_id, url, folder, args.force)


if __name__ == "__main__":
    main()

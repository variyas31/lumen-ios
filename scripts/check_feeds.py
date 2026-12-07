#!/usr/bin/env python3
"""Checks every feed in the catalogue: reachable, really a feed, how fresh, and whether items carry photos.

Usage: python3 scripts/check_feeds.py [--json out.json] [--markdown out.md]
Standard library only. Runs in CI (GitHub can reach the feeds; the build sandbox can't) or on a Mac.
"""
import concurrent.futures as cf, email.utils, json, re, sys, time, urllib.request, xml.etree.ElementTree as ET
from datetime import datetime, timezone
from pathlib import Path

CATALOGUE = Path(__file__).resolve().parent.parent / "ios/App/Resources/feed_catalogue.json"
UA = "Mozilla/5.0 (iPhone; CPU iPhone OS 27_1 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Mobile/15E148 Safari/604.1"
MEDIA = ("{http://search.yahoo.com/mrss/}content", "{http://search.yahoo.com/mrss/}thumbnail")


def local(tag):
    return tag.rsplit("}", 1)[-1].lower()


def parse_date(text):
    if not text:
        return None
    text = text.strip()
    try:
        return email.utils.parsedate_to_datetime(text)
    except Exception:
        pass
    try:
        return datetime.fromisoformat(text.replace("Z", "+00:00"))
    except Exception:
        return None


def check(feed):
    out = {"id": feed["id"], "publisher": feed["publisherID"], "url": feed["url"], "licence": feed.get("licence")}
    start = time.time()
    try:
        req = urllib.request.Request(feed["url"], headers={"User-Agent": UA, "Accept-Encoding": "gzip, deflate", "Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.8"})
        with urllib.request.urlopen(req, timeout=20) as r:
            out["status"] = r.status
            out["final_url"] = r.geturl()
            data = r.read(6 << 20)
            enc = (r.headers.get("Content-Encoding") or "").lower()
        if enc == "gzip" or data[:2] == b"\x1f\x8b":
            import gzip; data = gzip.decompress(data)
        elif enc == "deflate":
            import zlib; data = zlib.decompress(data)
    except urllib.error.HTTPError as e:
        out.update(status=e.code, ok=False, problem=f"HTTP {e.code}")
        return out
    except Exception as e:
        out.update(status=0, ok=False, problem=type(e).__name__ + ": " + str(e)[:120])
        return out
    out["ms"] = int((time.time() - start) * 1000)
    head = data[:600].lstrip().lower()
    if head.startswith(b"<!doctype html") or head.startswith(b"<html"):
        out.update(ok=False, problem="HTML page, not a feed")
        return out
    data = data.lstrip(b"\xef\xbb\xbf").lstrip()       # BOM / leading whitespace (XMLParser on iOS accepts these)
    try:
        root = ET.fromstring(data)
    except ET.ParseError as e:
        out.update(ok=False, problem="Not valid XML: " + str(e)[:80])
        return out
    items = [el for el in root.iter() if local(el.tag) in ("item", "entry")]
    with_image, newest = 0, None
    for it in items:
        has = False
        for el in it.iter():
            t = local(el.tag)
            if el.tag in MEDIA or (t == "enclosure" and (el.get("type", "").startswith("image") or re.search(r"\.(jpe?g|png|webp)", el.get("url", ""), re.I))):
                has = True
            elif t == "image" and (el.get("href") or (el.text or "").strip()):
                has = True
            elif t in ("description", "encoded", "content", "summary") and el.text and "<img" in el.text.lower():
                has = True
            if t in ("pubdate", "published", "updated", "date"):
                d = parse_date(el.text)
                if d and d.tzinfo is None:
                    d = d.replace(tzinfo=timezone.utc)
                if d and (newest is None or d > newest):
                    newest = d
        with_image += has
    out["items"] = len(items)
    out["with_image"] = with_image
    out["newest_hours"] = round((datetime.now(timezone.utc) - newest).total_seconds() / 3600, 1) if newest else None
    out["ok"] = len(items) > 0
    if not items:
        out["problem"] = "No items"
    elif out["newest_hours"] is not None and out["newest_hours"] > 24 * 14:
        out["problem"] = f"Stale: newest item {out['newest_hours'] / 24:.0f} days old"
    return out


def main():
    args = sys.argv[1:]
    cat = json.loads(CATALOGUE.read_text())
    with cf.ThreadPoolExecutor(12) as ex:
        results = list(ex.map(check, cat["feeds"]))
    ok = [r for r in results if r.get("ok") and not r.get("problem")]
    bad = [r for r in results if r not in ok]
    lines = [f"## Feed check: {len(ok)} of {len(results)} healthy", "",
             "| Feed | Status | Items | With photos | Newest | Problem |", "|---|---|---|---|---|---|"]
    for r in sorted(results, key=lambda r: (r in ok, r["id"])):
        img = f"{r.get('with_image', 0)}/{r.get('items', 0)}" if r.get("items") else "-"
        newest = f"{r['newest_hours']} h" if r.get("newest_hours") is not None else "-"
        lines.append(f"| {r['id']} | {r.get('status')} | {r.get('items', '-')} | {img} | {newest} | {r.get('problem', '')} |")
    if "--candidates" in args:
        cands = json.loads(Path(args[args.index("--candidates") + 1]).read_text())
        jobs = [{"id": fid, "publisherID": fid, "url": u} for fid, urls in cands.items() for u in urls]
        with cf.ThreadPoolExecutor(12) as ex:
            tried = list(ex.map(check, jobs))
        lines += ["", "## Candidate replacements", "", "| Feed | Candidate | Status | Items | With photos | Newest | Problem |", "|---|---|---|---|---|---|---|"]
        for r in tried:
            img = f"{r.get('with_image', 0)}/{r.get('items', 0)}" if r.get("items") else "-"
            newest = f"{r['newest_hours']} h" if r.get("newest_hours") is not None else "-"
            lines.append(f"| {r['id']} | {r['url']} | {r.get('status')} | {r.get('items', '-')} | {img} | {newest} | {r.get('problem', '')} |")
    md = "\n".join(lines)
    print(md)
    if "--json" in args:
        Path(args[args.index("--json") + 1]).write_text(json.dumps(results, indent=1, default=str))
    if "--markdown" in args:
        Path(args[args.index("--markdown") + 1]).write_text(md)
    return 0


if __name__ == "__main__":
    sys.exit(main())

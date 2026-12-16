#!/usr/bin/env python3
"""Builds the football benchmark corpus in benchmarks/footage/corpus/.

Sources (all free licences, see manifest.csv for each clip's licence and URL):
- Wikimedia Commons (public API): 16:9 football/soccer videos at 720p, 1080p and 4K.
- Mixkit (public listing pages): football and soccer clips in 720p (Mixkit License).
- 1440p has no native source here: those clips are downscaled from the 4K sources, and are labelled derived.

Each clip is trimmed to 4 seconds and re-encoded (H.264, CRF 16) at no more than 30 frames per second.
Usage: python3 benchmarks/fetch_corpus.py --source mixkit|commons|ia [--size S] [--limit N]
       python3 benchmarks/fetch_corpus.py --rebuild     (rebuilds manifest.csv from the clips on disk)
Requires: ffmpeg, ffprobe, Python 3 standard library.
"""
import csv, json, os, re, subprocess, sys, time, urllib.parse, urllib.request

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
CORPUS = os.path.join(ROOT, "benchmarks", "footage", "corpus")
UA = {"User-Agent": "frame-booster-benchmarks/1.0 (non-commercial benchmark collection)"}
LIMIT = int(sys.argv[sys.argv.index("--limit") + 1]) if "--limit" in sys.argv else None
MANIFEST = os.path.join(ROOT, "benchmarks", "manifest.csv")
MANIFEST_FIELDS = ["clip", "size", "origin", "source", "title", "license", "url", "fps"]

def arg_value(name):
    return sys.argv[sys.argv.index(name) + 1] if name in sys.argv else None

SOCCER = re.compile(r"soccer|football", re.I)
TITLE_OK = re.compile(r"soccer|football|player|match|game|goal|penalt|kick|dribbl|team|stadium|pitch|tackle|juggl|goalkeeper|referee|ball|field|fan", re.I)
AMERICAN = re.compile(r"american|nfl|gridiron|college|high school|super bowl|ncaa|florida vs georgia|bowl", re.I)
# Titles about ceremonies, celebrations and politics rather than match play are excluded.
NON_PLAY = re.compile(r"celebrat|ceremon|president|trump|parade|interview|press conference|trophy|handshake", re.I)
COMMONS_TITLE = re.compile(r"soccer|football|fifa|match|league|cup|goal|penalty|uefa|world cup|friendly|derby|stadium|kick|champions|fc |\bfc\b|vs", re.I)
SIZES = {"720p": (1280, 720), "1080p": (1920, 1080), "4k": (3840, 2160)}
MAX_MB = {"720p": 150, "1080p": 120, "4k": 120}  # largest source file downloaded, per size

CACHE = os.path.join(ROOT, "benchmarks", ".cache")

def get(url, tries=4):
    """Cached GET with retries and a pause between requests: the public APIs throttle (HTTP 429) and
    answer 'too busy' at times. Cached responses make a second run fast and kind to the servers."""
    import hashlib
    os.makedirs(CACHE, exist_ok=True)
    cached = os.path.join(CACHE, hashlib.sha256(url.encode()).hexdigest())
    if os.path.exists(cached):
        return open(cached, "rb").read()
    for attempt in range(tries):
        try:
            time.sleep(1.5)
            data = urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=60).read()
            if data.startswith(b'{"error"'):
                raise RuntimeError(data[:120])
            open(cached, "wb").write(data)
            return data
        except Exception as exc:  # retry on any transient failure, waiting longer each time
            if attempt == tries - 1:
                raise
            wait = 60 * (attempt + 1)
            print(f"retrying in {wait}s after: {exc}", flush=True)
            time.sleep(wait)

def fps_of(path_or_url):
    """Average frame rate of the first video stream; 0.0 when it cannot be read."""
    out = subprocess.run(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                          "stream=avg_frame_rate", "-of", "csv=p=0", path_or_url],
                         capture_output=True, text=True).stdout
    for token in out.split():
        if "/" in token:
            num, den = token.split("/")[:2]
            if float(den or 0) > 0:
                return float(num) / float(den)
        else:
            try:
                return float(token)
            except ValueError:
                continue
    return 0.0

def commons_candidates():
    titles = set()
    for q in ["football match", "soccer match", "football game", "soccer game", "football", "soccer"]:
        enc = urllib.parse.quote(q + " filetype:video")
        url = f"https://commons.wikimedia.org/w/api.php?action=query&list=search&srsearch={enc}&srnamespace=6&srlimit=500&format=json"
        try:
            results = json.loads(get(url))["query"]["search"]
        except Exception as exc:  # a busy search is skipped, not fatal; the other queries still count
            print(f"skipping Commons query {q!r}: {exc}", flush=True)
            continue
        for r in results:
            titles.add(r["title"])
    titles = sorted(titles)
    meta = {}
    for i in range(0, len(titles), 40):
        batch = titles[i:i + 40]
        q = urllib.parse.urlencode({"action": "query", "titles": "|".join(batch), "prop": "imageinfo",
                                    "iiprop": "url|size|mime|mediatype|extmetadata|duration", "format": "json"})
        for p in json.loads(get("https://commons.wikimedia.org/w/api.php?" + q))["query"]["pages"].values():
            if "imageinfo" not in p:
                continue
            ii = p["imageinfo"][0]
            em = ii.get("extmetadata", {})
            meta[p["title"]] = dict(url=ii["url"], w=ii.get("width"), h=ii.get("height"), dur=ii.get("duration"),
                                    mime=ii.get("mime"), size=ii.get("size", 0),
                                    license=em.get("LicenseShortName", {}).get("value", ""))
    picked = []
    for title, v in meta.items():
        if not (v["w"] and v["h"] and v["dur"]) or v["mime"] not in ("video/webm", "video/ogg"):
            continue
        if not 1.7 <= v["w"] / v["h"] <= 1.85 or v["dur"] < 4.0:
            continue
        if not COMMONS_TITLE.search(title) or AMERICAN.search(title) or NON_PLAY.search(title):
            continue
        for label, (w, h) in SIZES.items():
            # Full 4K and 1080p sources run to gigabytes; only files up to MAX_MB are downloaded.
            if (v["w"], v["h"]) == (w, h) and v.get("size", 0) <= MAX_MB[label] * 1e6:
                picked.append((label, title, v))
    return picked

def mixkit_candidates():
    slugs = set()
    for q in ["football", "soccer"]:
        for page in range(1, 13):
            url = f"https://mixkit.co/free-stock-video/{q}/" + ("" if page == 1 else f"?page={page}")
            for s in re.findall(r'href="/free-stock-video/([a-z0-9-]*-[0-9]+)/"', get(url).decode("utf-8", "replace")):
                slugs.add(s)
    picked = []
    for s in sorted(slugs):
        html = get(f"https://mixkit.co/free-stock-video/{s}/").decode("utf-8", "replace")
        mp4 = re.search(r"https?://assets\.mixkit\.co/videos/\d+/\d+-720\.mp4", html) or \
              re.search(r"assets\.mixkit\.co/videos/\d+/\d+-720\.mp4", html)
        desc = re.search(r"Download the free [^<\"]*", html)
        if not mp4 or not desc or not SOCCER.search(desc.group(0)) or AMERICAN.search(desc.group(0)):
            continue
        url = mp4.group(0) if mp4.group(0).startswith("http") else "https://" + mp4.group(0)
        title = desc.group(0).replace("Download the free HD stock video - ", "").replace("Download the free ", "")
        title = re.split(r"\. This video features", title)[0]  # the title only, not the site's tag list
        # The site also tags unrelated clips with a football word: keep titles that describe the game.
        if not TITLE_OK.search(title):
            continue
        picked.append(("720p", s, dict(url=url, license="Mixkit License", title=title)))
    return picked

RAW = os.path.join(ROOT, "benchmarks", ".raw")

def download(url, dst):
    """Downloads a whole source file (retrying), so trimming happens on a local copy."""
    if os.path.exists(dst) and os.path.getsize(dst) > 0:
        return dst
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    # Two attempts, then the clip is skipped and logged: a long wait here stalls the whole build.
    for attempt in range(2):
        time.sleep(30)  # pace the downloads: Commons answers 429 (too many requests) to bursts
        result = subprocess.run(["curl", "-sSfL", "-A", UA["User-Agent"], "-o", dst, url], capture_output=True, text=True)
        if result.returncode == 0:
            return dst
        print(f"download failed (attempt {attempt + 1}): {result.stderr.strip()[:90]}", flush=True)
        if os.path.exists(dst):
            os.remove(dst)
        time.sleep(90)
    raise RuntimeError("download failed, skipped: " + url[:80])

def encode(src, dst, scale=None):
    fps = fps_of(src)
    vf = []
    if fps > 30.01:
        vf.append("fps=30")
    if scale:
        vf.append(f"scale={scale[0]}:{scale[1]}:flags=lanczos")
    args = ["ffmpeg", "-v", "error", "-y", "-ss", "1" if scale is None else "0", "-i", src, "-t", "4", "-an"]
    if vf:
        args += ["-vf", ",".join(vf)]
    args += ["-c:v", "libx264", "-crf", "16", "-preset", "veryfast", "-pix_fmt", "yuv420p", dst]
    subprocess.run(args, check=True)
    return fps

def ia_candidates():
    """Internet Archive items with football or soccer titles and a CC or public-domain licence (ND excluded,
    because trimmed copies are adaptations). Only items with a 720p or 1080p file are kept."""
    search = json.load(open(os.path.join(CACHE, "ia_search.json"))) if os.path.exists(os.path.join(CACHE, "ia_search.json")) else None
    if search is None:
        os.makedirs(CACHE, exist_ok=True)
        q = '(soccer OR football) AND mediatype:movies AND (licenseurl:(*creativecommons* OR *publicdomain*))'
        params = urllib.parse.urlencode([("q", q), ("fl[]", "identifier"), ("fl[]", "title"), ("fl[]", "licenseurl"),
                                         ("rows", "500"), ("page", "1"), ("output", "json")])
        search = json.loads(get("https://archive.org/advancedsearch.php?" + params))["response"]["docs"]
        json.dump(search, open(os.path.join(CACHE, "ia_search.json"), "w"))
    soccer = re.compile(r"soccer|football", re.I)
    amer = re.compile(r"american|nfl|gridiron|tecmo|video game|xbox|playstation|madden|fifa 1|super bowl|bowl", re.I)
    lic = re.compile(r"publicdomain|cc0|/by/|/by-sa/|/by-nc/|/by-nc-sa/", re.I)
    picked = []
    for d in search:
        if not (soccer.search(d.get("title", "")) and not amer.search(d.get("title", "")) and lic.search(d.get("licenseurl", ""))):
            continue
        meta = json.loads(get(f"https://archive.org/metadata/{d['identifier']}"))
        best = None
        for f in meta.get("files", []):
            h = int(f.get("height") or 0)
            if f.get("format", "").lower() not in ("mpeg4", "h.264", "mpeg4 video", "ogg video", "webm", "matroska", "quicktime", "mpeg 4 video"):
                continue
            for label, (w_, h_) in SIZES.items():
                if h == h_ and int(f.get("width") or 0) == w_ and int(f.get("size") or 0) <= MAX_MB[label] * 1e6:
                    best = (label, f["name"], d)
        if best:
            label, name, doc = best
            url = f"https://archive.org/download/{doc['identifier']}/{urllib.parse.quote(name)}"
            picked.append((label, "ia", doc["identifier"], url, doc.get("title", ""), doc.get("licenseurl", "")))
    return picked

def gather(source):
    """Returns (label, origin, name, url, title, license) for one source."""
    if source == "mixkit":
        return [(label, "mixkit", slug, v["url"], v["title"], v["license"]) for label, slug, v in mixkit_candidates()]
    if source == "commons":
        only = arg_value("--size")
        return [(label, "commons", title, v["url"], title, v["license"]) for label, title, v in commons_candidates()
                if only is None or label == only]
    if source == "ia":
        return ia_candidates()
    raise SystemExit("unknown source " + source)

def rebuild_manifest():
    """Rebuilds manifest.csv from the clips on disk: each file gets the metadata of the source entry that
    produced it, and every 4K clip gets its 1440p derivative. Nothing is downloaded here."""
    entries = {}
    for source in ["mixkit", "commons"]:
        for label, origin, name, url, title, license_ in gather(source):
            clip_id = f"{origin}_{label}_{re.sub(r'[^A-Za-z0-9]+', '_', name)[:60]}"
            entries[clip_id] = (label, origin, url, title, license_)
    rows = []
    for label in ["720p", "1080p", "4k"]:
        folder = os.path.join(CORPUS, label)
        for f in sorted(os.listdir(folder)) if os.path.isdir(folder) else []:
            if not f.endswith(".mp4"):
                continue
            clip_id = f[:-4]
            label_, origin, url, title, license_ = entries.get(clip_id, (label, clip_id.split("_")[0], "", clip_id, ""))
            rows.append(dict(clip=clip_id, size=label, origin="native", source=origin, title=title,
                             license=license_, url=url, fps=round(fps_of(os.path.join(folder, f)), 3)))
            if label == "4k":
                dst_folder = os.path.join(CORPUS, "1440p_derived")
                os.makedirs(dst_folder, exist_ok=True)
                dst = os.path.join(dst_folder, clip_id + "_1440.mp4")
                if not os.path.exists(dst):
                    encode(os.path.join(folder, f), dst, scale=(2560, 1440))
                rows.append(dict(rows[-1], clip=clip_id + "_1440", size="1440p", origin="derived from 4K"))
    with open(MANIFEST, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=MANIFEST_FIELDS)
        w.writeheader()
        for r in rows:
            w.writerow({k: r.get(k, "") for k in MANIFEST_FIELDS})
    print(f"manifest rebuilt: {len(rows)} rows", flush=True)

def main():
    if "--rebuild" in sys.argv:
        return rebuild_manifest()
    source = arg_value("--source") or "mixkit"
    jobs = gather(source)
    if LIMIT:
        jobs = jobs[:LIMIT]
    print(f"{len(jobs)} {source} clips selected", flush=True)
    new_rows = []
    for n, (label, origin, name, url, title, license_) in enumerate(jobs, 1):
        clip_id = f"{origin}_{label}_{re.sub(r'[^A-Za-z0-9]+', '_', name)[:60]}"
        folder = os.path.join(CORPUS, label)
        os.makedirs(folder, exist_ok=True)
        dst = os.path.join(folder, clip_id + ".mp4")
        try:
            if not os.path.exists(dst):
                local = download(url, os.path.join(RAW, clip_id, "source" + os.path.splitext(url.split("?")[0])[1]))
                src_fps = encode(local, dst)
            else:
                src_fps = fps_of(dst)
        except Exception as exc:  # one unreadable source is skipped and logged
            print(f"skipping {clip_id}: {str(exc)[:120]}", flush=True)
            if os.path.exists(dst):
                os.remove(dst)
            continue
        new_rows.append(dict(clip=clip_id, size=label, origin="native", source=origin, title=title,
                             license=license_, url=url, fps=round(src_fps, 3)))
        print(f"[{n}/{len(jobs)}] {clip_id} {label} fps {src_fps:.2f}", flush=True)
    # Derived 1440p: each 4K clip of this source downscaled to 2560x1440.
    for row in [r for r in new_rows if r["size"] == "4k"]:
        src_path = os.path.join(CORPUS, "4k", row["clip"] + ".mp4")
        folder = os.path.join(CORPUS, "1440p_derived")
        os.makedirs(folder, exist_ok=True)
        dst = os.path.join(folder, row["clip"] + "_1440.mp4")
        try:
            if not os.path.exists(dst):
                encode(src_path, dst, scale=(2560, 1440))
        except Exception as exc:
            print(f"skipping derived {row['clip']}: {str(exc)[:100]}", flush=True)
            continue
        new_rows.append(dict(row, clip=row["clip"] + "_1440", size="1440p", origin="derived from 4K"))
    # Merge into the manifest: rows of this source are replaced, rows of other sources are kept.
    # Rows are replaced per (source, size): processing one size never drops the rows of another size.
    replaced = {(source, r["size"]) for r in new_rows}
    existing = []
    if os.path.exists(MANIFEST):
        with open(MANIFEST, newline="") as fh:
            existing = [r for r in csv.DictReader(fh) if (r["source"], r["size"]) not in replaced]
    rows = existing + new_rows
    with open(MANIFEST, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=MANIFEST_FIELDS)
        w.writeheader()
        for r in rows:
            w.writerow({k: r.get(k, "") for k in MANIFEST_FIELDS})
    print(f"manifest now lists {len(rows)} clips ({source}: {len(new_rows)} new)", flush=True)

if __name__ == "__main__":
    main()

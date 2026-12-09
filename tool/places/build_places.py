#!/usr/bin/env python3
"""
Builds the app's offline place-search files from the free Overture Maps "places" data.

  python tool/places/build_places.py --out site --region south

Output (served as a static website, e.g. GitHub Pages):
  site/manifest.json         list of area files: id, box, number of places, size, version
  site/towns.json            towns and cities (to find "… harur" even far away)
  site/t/<id>.json           the places of one area (a square, split again in busy cities)

Each area file:  {"v":1,"b":[south,west,north,east],"p":[[name, category, lat*1e5, lng*1e5, area, other names], ...]}
  other names: the place's name in Tamil / Hindi / Kannada / Telugu / Malayalam when Overture has it, "|" separated
  (so "மதுரை" or "मदुरै" finds Madurai); left out when there is none.

Data: Overture Maps Foundation (CDLA-Permissive-2.0 / Apache-2.0; places contain no OpenStreetMap data).
Read straight from Overture's public cloud storage with DuckDB — only the region asked for is read.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import urllib.request

import duckdb

# boxes: south, west, north, east
REGIONS = {
    "tamilnadu": (8.0, 76.2, 13.6, 80.4),
    "south": (8.0, 72.5, 19.6, 84.8),  # TN, Kerala, Karnataka, AP, Telangana, Puducherry, Goa
    "india": (6.5, 68.0, 35.7, 97.5),
}
MAX_PER_FILE = 20000  # a busy square is split into four until each file has at most this many places
MAX_DEPTH = 6  # 1° → about 1.7 km at most
MIN_CONF = 0.45  # Overture's confidence that the place exists (0..1)
ALT_LANGS = ("ta", "hi", "kn", "te", "ml")  # names in these languages are kept for search


def alt_names(common, primary):
    """names.common (a MAP) as DuckDB hands it to Python: a dict, or {"key": [...], "value": [...]}."""
    if not common:
        return ""
    if isinstance(common, dict) and "key" in common and "value" in common and isinstance(common["key"], list):
        common = dict(zip(common["key"], common["value"]))
    if isinstance(common, list):  # list of {"key","value"} pairs
        common = {x.get("key"): x.get("value") for x in common if isinstance(x, dict)}
    if not isinstance(common, dict):
        return ""
    out = []
    for lang in ALT_LANGS:
        v = common.get(lang)
        if v and v != primary and v not in out:
            out.append(str(v)[:60])
    return "|".join(out)[:200]


def latest_release() -> str:
    """Newest Overture release, e.g. "2026-11-18.0". Three ways, in case one of them moves again."""
    def get(url):
        req = urllib.request.Request(url, headers={"User-Agent": "trip-map-places/1.0"})
        with urllib.request.urlopen(req, timeout=60) as r:
            return r.read()

    # 1. the STAC catalog (current official place)
    try:
        v = json.loads(get("https://stac.overturemaps.org/catalog.json")).get("latest")
        if v:
            return v
    except Exception as e:
        print(f"STAC catalog: {e}", flush=True)
    # 2. the old release list
    try:
        v = json.loads(get("https://labs.overturemaps.org/data/releases.json")).get("latest")
        if v:
            return v
    except Exception as e:
        print(f"releases.json: {e}", flush=True)
    # 3. the folders in Overture's public storage: release/<version>/
    xml = get("https://overturemaps-us-west-2.s3.us-west-2.amazonaws.com/?list-type=2&prefix=release/&delimiter=/").decode()
    vs = sorted(re.findall(r"<Prefix>release/([0-9]{4}-[0-9]{2}-[0-9]{2}\.[0-9]+)/</Prefix>", xml))
    if not vs:
        raise SystemExit("Could not find the latest Overture release. Run again with --release YYYY-MM-DD.N")
    return vs[-1]


def cols(con, path):
    return {r[0] for r in con.execute(f"DESCRIBE SELECT * FROM read_parquet('{path}', hive_partitioning=1)").fetchall()}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="site")
    ap.add_argument("--region", default="south", help=" / ".join(REGIONS) + " or s,w,n,e")
    ap.add_argument("--release", default="")
    a = ap.parse_args()

    box = REGIONS.get(a.region) or tuple(float(x) for x in a.region.split(","))
    s, w, n, e = box
    rel = a.release or latest_release()
    print(f"Overture release {rel}, region {a.region} {box}", flush=True)

    con = duckdb.connect()
    con.execute("INSTALL httpfs; LOAD httpfs; SET s3_region='us-west-2';")
    base = f"s3://overturemaps-us-west-2/release/{rel}"
    ppath = f"{base}/theme=places/type=place/*"
    pc = cols(con, ppath)
    cat = "basic_category" if "basic_category" in pc else "categories.primary"
    status = "AND (operating_status IS NULL OR operating_status <> 'closed')" if "operating_status" in pc else ""
    conf = f"AND confidence >= {MIN_CONF}" if "confidence" in pc else ""
    # other-language names (names.common is a MAP language → name); NULL when this release has none
    has_common = "common" in str(con.execute(f"SELECT typeof(names) FROM read_parquet('{ppath}', hive_partitioning=1) LIMIT 1").fetchone()[0])
    common = "names.common" if has_common else "NULL"

    print("Reading places…", flush=True)
    rows = con.execute(f"""
        SELECT names.primary AS name, {cat} AS cat, bbox.ymin AS lat, bbox.xmin AS lng,
               addresses[1].locality AS area, addresses[1].country AS cc, {common} AS common
        FROM read_parquet('{ppath}', hive_partitioning=1)
        WHERE bbox.xmin BETWEEN {w} AND {e} AND bbox.ymin BETWEEN {s} AND {n}
          AND names.primary IS NOT NULL {conf} {status}
    """).fetchall()
    # keep India only (the box also touches Sri Lanka); places with no country are kept
    pts = [r for r in rows if not r[5] or r[5] == "IN"]
    print(f"{len(pts):,} places", flush=True)

    print("Reading towns…", flush=True)
    dpath = f"{base}/theme=divisions/type=division/*"
    dc = cols(con, dpath)
    cls = "class" if "class" in dc else "NULL"
    dcommon = "names.common" if "common" in str(con.execute(f"SELECT typeof(names) FROM read_parquet('{dpath}', hive_partitioning=1) LIMIT 1").fetchone()[0]) else "NULL"
    towns = con.execute(f"""
        SELECT names.primary, bbox.ymin, bbox.xmin, subtype, {cls}, {dcommon}
        FROM read_parquet('{dpath}', hive_partitioning=1)
        WHERE country = 'IN' AND bbox.xmin BETWEEN {w} AND {e} AND bbox.ymin BETWEEN {s} AND {n}
          AND names.primary IS NOT NULL
          AND (subtype IN ('county', 'localadmin') OR (subtype = 'locality' AND ({cls} IS NULL OR {cls} IN ('city', 'town'))))
    """).fetchall()
    print(f"{len(towns):,} towns / districts", flush=True)

    # ---- cut into squares: 1° cells, split into four until small enough
    out = a.out
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(f"{out}/t")
    cells = {}
    for p in pts:
        cells.setdefault((int(p[2] // 1), int(p[3] // 1)), []).append(p)

    tiles = []

    def write(tid, b, ps):
        data = {
            "v": 1,
            "b": [round(x, 5) for x in b],
            "p": [[p[0][:100], (p[1] or "")[:40], round(p[2] * 1e5), round(p[3] * 1e5), (p[4] or "")[:60],
                   *([a] if (a := alt_names(p[6], p[0])) else [])] for p in ps],
        }
        txt = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        with open(f"{out}/t/{tid}.json", "w", encoding="utf-8") as f:
            f.write(txt)
        h = hashlib.sha1(txt.encode()).hexdigest()[:10]
        tiles.append([tid, *[round(x, 5) for x in b], len(ps), len(txt.encode()), h])

    def split(tid, b, ps, depth):
        if len(ps) <= MAX_PER_FILE or depth >= MAX_DEPTH:
            write(tid, b, ps)
            return
        s0, w0, n0, e0 = b
        ml, mg = (s0 + n0) / 2, (w0 + e0) / 2
        quads = [(s0, w0, ml, mg), (s0, mg, ml, e0), (ml, w0, n0, mg), (ml, mg, n0, e0)]
        for i, q in enumerate(quads):
            sub = [p for p in ps if q[0] <= p[2] < q[2] and q[1] <= p[3] < q[3]]
            if sub:
                split(f"{tid}{i}", q, sub, depth + 1)

    for (la, lo), ps in sorted(cells.items()):
        split(f"{la}_{lo}_", (la, lo, la + 1, lo + 1), ps, 0)

    with open(f"{out}/towns.json", "w", encoding="utf-8") as f:
        json.dump({"v": 1, "p": [[t[0][:80], round(t[1] * 1e5), round(t[2] * 1e5), 1 if t[3] == "county" else 0,
                                  *([a] if (a := alt_names(t[5], t[0])) else [])] for t in towns]},
                  f, ensure_ascii=False, separators=(",", ":"))
    man = {
        "v": 1,
        "release": rel,
        "region": list(box),
        "places": len(pts),
        "bytes": sum(t[6] for t in tiles),
        "attribution": "Places © Overture Maps Foundation (CDLA-Permissive-2.0)",
        "t": tiles,  # [id, south, west, north, east, places, bytes, hash]
    }
    with open(f"{out}/manifest.json", "w") as f:
        json.dump(man, f, separators=(",", ":"))
    with open(f"{out}/.nojekyll", "w") as f:
        f.write("")

    mb = man["bytes"] / 1e6
    biggest = max(tiles, key=lambda t: t[6]) if tiles else None
    report = (
        f"### Place files — {a.region}\n\n"
        f"- Overture release: `{rel}`\n- Places: **{len(pts):,}**\n- Towns / districts: {len(towns):,}\n"
        f"- Area files: {len(tiles):,}\n- Total size: **{mb:,.1f} MB** (served compressed, roughly a quarter of this)\n"
        + (f"- Biggest file: `{biggest[0]}` — {biggest[5]:,} places, {biggest[6] / 1e6:.2f} MB\n" if biggest else "")
    )
    print(report)
    if os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as f:
            f.write(report)
    if mb > 900:
        print("::warning::Over 900 MB — GitHub Pages allows 1 GB per site. Use a smaller region.", file=sys.stderr)


if __name__ == "__main__":
    main()

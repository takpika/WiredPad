"""Puts the rendered images on App Store Connect, replacing the ones in the same sets.
usage: upload.py VERSION_ID OUT_DIR [ipad|duo|iphone]...   (ASC_KEY, ASC_KEY_ID, ASC_ISSUER in the environment)
Needs asc.py, a small App Store Connect API client, from the appstore-listing-ja skill."""
import concurrent.futures as cf, hashlib, pathlib, sys, time, urllib.request
sys.path.insert(0, str(pathlib.Path.home() / ".claude/skills/appstore-listing-ja/scripts"))
import asc
version, out = sys.argv[1], pathlib.Path(sys.argv[2])
TYPES = {"ipad": "APP_IPAD_PRO_3GEN_129", "duo": "APP_IPHONE_DUO", "iphone": "APP_IPHONE_67"}

def call(method, path, body=None):
    status, data = asc.call(method, path, body)
    if status >= 400: raise SystemExit(f"{method} {path}: {status} {data}")
    return data
def rel(kind, id): return {"data": {"type": kind, "id": id}}

def fill(lang, loc, kind):
    files = sorted(out.glob(f"{lang}-{kind}-*.png")); assert files, (lang, kind)
    sets = call("GET", f"/v1/appStoreVersionLocalizations/{loc}/appScreenshotSets")["data"]
    set_id = next((s["id"] for s in sets if s["attributes"]["screenshotDisplayType"] == TYPES[kind]), None)
    if not set_id:
        set_id = call("POST", "/v1/appScreenshotSets", {"data": {"type": "appScreenshotSets", "attributes": {"screenshotDisplayType": TYPES[kind]}, "relationships": {"appStoreVersionLocalization": rel("appStoreVersionLocalizations", loc)}}})["data"]["id"]
    for old in call("GET", f"/v1/appScreenshotSets/{set_id}/appScreenshots")["data"]: call("DELETE", f"/v1/appScreenshots/{old['id']}")
    ids = []
    for f in files:
        raw = f.read_bytes()
        shot = call("POST", "/v1/appScreenshots", {"data": {"type": "appScreenshots", "attributes": {"fileName": f.name, "fileSize": len(raw)}, "relationships": {"appScreenshotSet": rel("appScreenshotSets", set_id)}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            urllib.request.urlopen(urllib.request.Request(op["url"], method=op["method"], data=raw[op["offset"]:op["offset"] + op["length"]], headers={h["name"]: h["value"] for h in op["requestHeaders"]}), timeout=60).read()
        call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {"type": "appScreenshots", "id": shot["id"], "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(raw).hexdigest()}}})
        ids.append(shot["id"])
    call("PATCH", f"/v1/appScreenshotSets/{set_id}/relationships/appScreenshots", {"data": [{"type": "appScreenshots", "id": i} for i in ids]})
    for _ in range(30):  # until App Store Connect has read every image
        shots = call("GET", f"/v1/appScreenshotSets/{set_id}/appScreenshots")["data"]
        states = [(s["attributes"]["fileName"], s["attributes"]["assetDeliveryState"]["state"], s["attributes"]["assetDeliveryState"].get("errors")) for s in shots]
        if all(s[1] in ("COMPLETE", "FAILED") for s in states): break
        time.sleep(3)
    return states, len(files)

locs = {l["attributes"]["locale"][:2]: l["id"] for l in call("GET", f"/v1/appStoreVersions/{version}/appStoreVersionLocalizations")["data"]}
ok = True
with cf.ThreadPoolExecutor(6) as pool:
    for job in [pool.submit(fill, lang, loc, kind) for lang, loc in locs.items() for kind in sys.argv[3:] or TYPES]:
        states, wanted = job.result(); print(*states, sep="\n")
        ok &= len(states) == wanted and all(s[1] == "COMPLETE" for s in states)
sys.exit(not ok)

#!/usr/bin/env python3
"""Puts a build that App Store Connect already has up for review, with the texts from listing.md.

  submit.py BUILD             makes the version, writes its texts, attaches the build and checks it all
  submit.py BUILD --submit    does the same, then sends the version to App Review

For .github/workflows/release.yml. ASC_KEY is the path of the App Store Connect API key, ASC_KEY_ID
and ASC_ISSUER belong to it. Anyone can read the log, so the review contact is never printed.
The pictures are taken over from the version before; shots/upload.py changes them.
"""
import base64, json, os, pathlib, plistlib, subprocess, sys, time, urllib.error, urllib.request

APP = "6852442142"
CONTACT = ("contactFirstName", "contactLastName", "contactEmail", "contactPhone", "demoAccountName", "demoAccountRequired")
EDITABLE = ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED", "INVALID_BINARY")
ROOT = pathlib.Path(__file__).resolve().parent.parent
_token = (0, "")


def token():
    global _token
    now = int(time.time())
    if now - _token[0] < 600:
        return _token[1]
    b64 = lambda b: base64.urlsafe_b64encode(b).rstrip(b"=")
    head = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    body = {"iss": os.environ["ASC_ISSUER"], "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    text = b64(json.dumps(head).encode()) + b"." + b64(json.dumps(body).encode())
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY"]], input=text, capture_output=True, check=True).stdout
    # openssl gives 30 len 02 len r 02 len s; the token wants r and s, 32 bytes each.
    r_end = 4 + der[3]
    r, s = der[4:r_end], der[r_end + 2:]
    raw = b"".join(int.from_bytes(n, "big").to_bytes(32, "big") for n in (r, s))
    _token = (now, (text + b"." + b64(raw)).decode())
    return _token[1]


def call(method, path, body=None):
    for attempt in range(4):
        request = urllib.request.Request("https://api.appstoreconnect.apple.com" + path, method=method,
                                         data=json.dumps(body).encode() if body is not None else None,
                                         headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=60) as answer:
                text = answer.read()
                return json.loads(text) if text else {}
        except urllib.error.HTTPError as error:
            text = error.read().decode("utf-8", "replace")
            if error.code < 500 or method == "POST" or attempt == 3:
                codes = [(e.get("code"), e.get("detail")) for e in json.loads(text or "{}").get("errors", [])] if text[:1] == "{" else text[:300]
                sys.exit(f"error: {method} {path}: {error.code} {codes}")
        except urllib.error.URLError as error:
            if method == "POST" or attempt == 3:
                sys.exit(f"error: {method} {path}: {error}")
        time.sleep(5 * (attempt + 1))


def patch(kind, id, attributes):
    return call("PATCH", f"/v1/{kind}/{id}", {"data": {"type": kind, "id": id, "attributes": attributes}})


def create(kind, attributes, **relationships):
    data = {"type": kind, "relationships": {name: {"data": {"type": to[0], "id": to[1]}} for name, to in relationships.items()}}
    if attributes:
        data["attributes"] = attributes
    return call("POST", f"/v1/{kind}", {"data": data})["data"]


def between(text, start, end=None):
    if start not in text:
        sys.exit(f"error: listing.md has no {start}")
    text = text.split(start, 1)[1]
    text = (text.split(end, 1)[0] if end else text).strip()
    if not text:
        sys.exit(f"error: nothing after {start} in listing.md")
    return text


def main():
    number, submit = sys.argv[1], "--submit" in sys.argv[2:]
    version = plistlib.loads((ROOT / "Pad/Info.plist").read_bytes())["CFBundleShortVersionString"]
    listing = (ROOT / "appstore/listing.md").read_text()
    ja, en = between(listing, "## 日本語", "## English"), between(listing, "## English", "## 共通")
    # The version is in the heading, so a new version can't go out with the old "What's New".
    texts = {"ja": {"description": between(ja, "**説明**", "**新機能"), "whatsNew": between(ja, f"**新機能（{version}）**", "**キーワード**")},
             "en-US": {"description": between(en, "**Description**", "**What's New"), "whatsNew": between(en, f"**What's New ({version})**", "**Keywords**")}}
    notes = between(listing, "## 審査メモ（英語）")

    build = None
    for _ in range(80):
        found = call("GET", f"/v1/builds?filter[app]={APP}&filter[version]={number}&filter[preReleaseVersion.version]={version}")["data"]
        state = found[0]["attributes"]["processingState"] if found else "not there yet"
        if state in ("FAILED", "INVALID"):
            sys.exit(f"error: App Store Connect says build {number} is {state}")
        if state == "VALID":
            build = found[0]["id"]
            break
        time.sleep(30)
    if not build:
        sys.exit(f"error: build {number} is still {state} after 40 minutes")
    print(f"build {number} of {version}: VALID")

    versions = call("GET", f"/v1/apps/{APP}/appStoreVersions?filter[platform]=IOS&limit=50")["data"]
    mine = next((v for v in versions if v["attributes"]["versionString"] == version), None)
    if not mine:
        mine = create("appStoreVersions", {"platform": "IOS", "versionString": version, "releaseType": "AFTER_APPROVAL"}, app=("apps", APP))
    elif mine["attributes"]["appStoreState"] not in EDITABLE:
        sys.exit(f"error: version {version} is {mine['attributes']['appStoreState']} and can't be changed")
    id = mine["id"]
    call("PATCH", f"/v1/appStoreVersions/{id}/relationships/build", {"data": {"type": "builds", "id": build}})
    for local in call("GET", f"/v1/appStoreVersions/{id}/appStoreVersionLocalizations")["data"]:
        patch("appStoreVersionLocalizations", local["id"], texts[local["attributes"]["locale"]])

    contact = None
    for other in sorted((v for v in versions if v["id"] != id), key=lambda v: v["attributes"]["createdDate"], reverse=True):
        detail = call("GET", f"/v1/appStoreVersions/{other['id']}/appStoreReviewDetail").get("data")
        if detail and detail["attributes"]["contactEmail"]:
            contact = {k: detail["attributes"][k] for k in CONTACT if detail["attributes"].get(k) is not None}
            break
    if not contact:
        sys.exit("error: no earlier version has a review contact to take over")
    detail = call("GET", f"/v1/appStoreVersions/{id}/appStoreReviewDetail").get("data")
    if detail:
        patch("appStoreReviewDetails", detail["id"], {**contact, "notes": notes})
    else:
        create("appStoreReviewDetails", {**contact, "notes": notes}, appStoreVersion=("appStoreVersions", id))

    # Read everything back before anything is sent.
    wrong = []
    now = call("GET", f"/v1/appStoreVersions/{id}")["data"]["attributes"]
    print(f"version {now['versionString']}: {now['appStoreState']}, release {now['releaseType']}")
    attached = call("GET", f"/v1/appStoreVersions/{id}/build")["data"]
    if attached["id"] != build:
        wrong.append("another build is attached")
    locals_ = call("GET", f"/v1/appStoreVersions/{id}/appStoreVersionLocalizations")["data"]
    if {l["attributes"]["locale"] for l in locals_} != set(texts):
        wrong.append("the languages are not the ones in listing.md")
    for local in locals_:
        have = local["attributes"]
        wrong += [f"{have['locale']} {k}" for k, v in texts[have["locale"]].items() if have[k] != v]
        wrong += [f"{have['locale']} {k} is empty" for k in ("keywords", "supportUrl") if not have[k]]
        sets = call("GET", f"/v1/appStoreVersionLocalizations/{local['id']}/appScreenshotSets")["data"]
        pictures = {s["attributes"]["screenshotDisplayType"]: call("GET", f"/v1/appScreenshotSets/{s['id']}/appScreenshots")["data"] for s in sets}
        print(f"{have['locale']}: texts written, pictures", {k: len(v) for k, v in pictures.items()})
        if len(pictures) < 3 or not all(pictures.values()):
            wrong.append(f"{have['locale']} pictures")
        wrong += [f"{have['locale']} {p['attributes']['fileName']}" for v in pictures.values() for p in v
                  if (p["attributes"].get("assetDeliveryState") or {}).get("state") != "COMPLETE"]
    have = call("GET", f"/v1/appStoreVersions/{id}/appStoreReviewDetail")["data"]["attributes"]
    if have["notes"] != notes or any(have[k] != v for k, v in contact.items()):
        wrong.append("review notes or contact")
    if wrong:
        sys.exit("error: not as it should be: " + ", ".join(wrong))
    print("everything reads back as written")
    if not submit:
        print("not submitted: that was not asked for")
        return

    open_ = [s for s in call("GET", f"/v1/reviewSubmissions?filter[app]={APP}&filter[platform]=IOS")["data"]
             if s["attributes"]["state"] not in ("COMPLETE", "CANCELING")]
    submission = open_[0]["id"] if open_ else create("reviewSubmissions", {"platform": "IOS"}, app=("apps", APP))["id"]
    if not call("GET", f"/v1/reviewSubmissions/{submission}/items")["data"]:
        create("reviewSubmissionItems", {}, reviewSubmission=("reviewSubmissions", submission), appStoreVersion=("appStoreVersions", id))
    patch("reviewSubmissions", submission, {"submitted": True})
    for _ in range(12):
        time.sleep(5)
        state = call("GET", f"/v1/appStoreVersions/{id}")["data"]["attributes"]["appStoreState"]
        if state in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            print(f"version {version}: {state}")
            return
    sys.exit(f"error: sent, but version {version} is {state}")


if __name__ == "__main__":
    main()

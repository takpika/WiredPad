"""Renders the App Store images from scenes.py. usage: render.py SHOT_DIR OUT_DIR [NAME_PART]"""
import json, pathlib, sys, urllib.parse
from playwright.sync_api import sync_playwright
from scenes import scenes
here = pathlib.Path(__file__).resolve().parent; shots = pathlib.Path(sys.argv[1]).resolve(); out = pathlib.Path(sys.argv[2]); out.mkdir(parents=True, exist_ok=True)
with sync_playwright() as p:
    b = p.chromium.launch(channel="chrome", args=["--force-gpu-mem-available-mb=4096"]); page = b.new_page()
    for s in scenes():
        if len(sys.argv) > 3 and sys.argv[3] not in s["name"]: continue
        for d in s["devices"]: d["image"] = (shots / d["image"]).as_uri()
        page.set_viewport_size({"width": s["canvas"][0], "height": s["canvas"][1]})
        page.goto("about:blank"); page.goto((here / "page.html").as_uri() + "#" + urllib.parse.quote(json.dumps(s)))
        page.wait_for_function("document.images.length>1&&[...document.images].every(i=>i.complete&&i.naturalWidth)&&document.fonts.status=='loaded'")
        page.evaluate("Promise.all([...document.images].map(i=>i.decode()))"); page.screenshot(); page.wait_for_timeout(800)   # the turned screens are drawn a little later
        page.screenshot(path=out / f"{s['name']}.png")
    b.close()

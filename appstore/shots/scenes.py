"""The App Store images: what each one says and shows. Sizes are pixels of the finished image."""
CANVAS = {"ipad": (2752, 2064), "duo": (2853, 2007), "iphone": (1320, 2868)}
POINTS = {"ipad": (1376, 1032), "duo": (1426, 1002), "iphone": (660, 1434), "mac": (1440, 900)}
TEXT = {  # kicker, title
    "ja": {"touch": ("いつもの指の動きで", "Macの画面を<br><b>指でさわれる</b>"),
           "pencil": ("写真にも、ボードにも", "Apple Pencilで<br><b>そのまま書ける</b>"),
           "second": ("Macのとなりに、もう1枚", "作業の場所が<br><b>ぐっと広がる</b>"),
           "cable": ("抜いても、Wi‑Fiでそのまま続く", "ケーブル1本で<br><b>すぐつながる</b>")},
    "en": {"touch": ("Moves you already know", "Touch your<br><b>Mac’s screen</b>"),
           "pencil": ("On photos, on boards", "Write on it with<br><b>Apple Pencil</b>"),
           "second": ("Right next to your Mac", "More room<br><b>for your work</b>"),
           "cable": ("Unplug it and carry on over Wi‑Fi", "Connect with<br><b>a single cable</b>")}}
TURN = [[[960, 388], [1105, 322], 62], [[960, 388], [815, 454], 62]]      # turning the jellyfish photo
TURN_DUO = [[[960, 385], [1105, 319], 62], [[960, 385], [815, 451], 62]]
SPREAD = [[[300, 560], [430, 400]], [[250, 700], [130, 880]]]             # zooming into the bird

def scenes():
    for lang in ("ja", "en"):
        def dev(kind, shot, x, y, w, **more):
            tag = {"iphone": "phone"}.get(kind, kind)
            return dict(kind=kind, image=f"{lang}-{shot}.png" if kind == "mac" else f"{lang}-{shot}-{tag}.png", points=POINTS[kind], x=x, y=y, w=w, **more)
        def scene(kind, number, key, devices, **more):
            kicker, title = TEXT[lang][key]
            return dict(name=f"{lang}-{kind}-{number}", lang=lang, canvas=CANVAS[kind], kicker=kicker, title=title, devices=devices, **more)
        yield scene("ipad", 1, "touch", [dev("ipad", "touch", 366, 556, 1950, touches=TURN)])
        yield scene("ipad", 2, "pencil", [dev("ipad", "pen", 366, 556, 1950, pencil=(1010, 331, 38, 74))])
        yield scene("ipad", 3, "second", [dev("mac", "mac", 150, 640, 1560), dev("ipad", "notes", 1310, 960, 1240)])
        yield scene("ipad", 4, "cable", [dev("ipad", "sea", 366, 556, 1950)], cable="M2380 1320 C2560 1320 2600 1420 2600 1560 C2600 1760 2640 1900 2780 1940", cableWidth=26, plugs=[[2420, 1320, 90, 50]])
        yield scene("duo", 1, "touch", [dev("duo", "touch", 400, 556, 2000, touches=TURN_DUO)])
        yield scene("duo", 2, "pencil", [dev("duo", "pen", 400, 556, 2000, pencil=(1010, 331, 38, 74))])
        yield scene("duo", 3, "second", [dev("mac", "mac", 150, 620, 1700), dev("duo", "notes", 1560, 1040, 1100)])
        # The port is on the open Duo's bottom edge, 24% from its left (the drawing in Apple's iPhone User Guide).
        yield scene("duo", 4, "cable", [dev("duo", "sea", 553, 540, 1700)], cable="M976 1780 V1890 C976 1985 1060 2010 1240 2040", cableWidth=26, plugs=[[976, 1824, 50, 90]])
        yield scene("iphone", 1, "touch", [dev("iphone", "bird", 165, 700, 936, touches=SPREAD)])
        yield scene("iphone", 2, "second", [dev("mac", "mac", 110, 720, 1400), dev("iphone", "notes", 520, 1130, 700)])
        yield scene("iphone", 3, "cable", [dev("iphone", "sea", 230, 690, 806)], cable="M660 2480 V2640 C660 2760 700 2820 820 2900", cableWidth=24, plugs=[[660, 2535, 46, 84]])

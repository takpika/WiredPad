#!/usr/bin/env python3
"""Finds names that the oldest macOS lacks and that the app reads before it has looked at the version.

    check-older-macos.py PROGRAM

A name of a newer macOS is nothing on an older one, and reading it ends the app there. The compiler
may move such a read to before the #available that guards it, as it did with one in a loop, and only
the finished program tells. A read is fine after a check of the version in the same function, or if
every call of that function comes after one."""
import re
import subprocess
import sys

program = sys.argv[1]
found = 0
for arch in subprocess.run(["lipo", "-archs", program], check=True, capture_output=True, text=True).stdout.split():
    symbols = subprocess.run(["nm", "-arch", arch, "-m", program], check=True, capture_output=True, text=True).stdout
    # The values among them: Apple's constants begin with a k or their framework's letters.
    newer = set(re.findall(r"\(undefined\) weak external (_(?:k|[A-Z]{2,})\w+) ", symbols))
    newer = {name for name in newer if not name.startswith(("_OBJC_", "_NSApp"))}
    function, checked, reads, calls = "", False, [], {}
    listing = subprocess.Popen(["xcrun", "otool", "-arch", arch, "-tV", program], stdout=subprocess.PIPE,
                               text=True, errors="replace")
    for line in listing.stdout:
        if not re.match(r"[0-9a-f]{16}\t", line):
            if line.endswith(":\n"):
                function, checked = line.strip()[:-1], False
            continue
        if "VersionAtLeast" in line:
            checked = True
        if call := re.search(r"\t(?:callq?|jmp|bl?)\t(_\S+)", line):
            calls.setdefault(call[1], []).append(checked)
        if "literal pool symbol address: " in line:
            name = line.split("literal pool symbol address: ")[1].strip()
            if name in newer:
                reads.append((name, function, checked))
    if listing.wait():
        sys.exit("otool failed")
    for name, function, checked in reads:
        callers = calls.get(function, [])
        if not checked and not (callers and all(callers)):
            found += 1
            print(f"{arch}: {name} is read without a check of the macOS version in {function}")
    print(f"{arch}: {len(reads)} reads of {len(newer)} newer names, {found} too early so far")
sys.exit(found > 0)

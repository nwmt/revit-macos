#!/usr/bin/env python3
"""One appSettings key in Revit.exe.config (step cfgcache): python3 tools/revitconfig.py <config> <backup> <key> <value>.

Adds <add key="…" value="…" /> to <appSettings>, or changes the value of the one that is there. The text around it
stays as it was, line endings included. Before the first change the file is copied to <backup> (never overwritten:
the original stays the original). The new text is written next to the file, parsed as XML, and only then renamed
over it, so a failure leaves the file as it was. Prints what it did: added, changed or unchanged. Exit 1 with a
message: no file, no <appSettings>, not XML, more than one such key, or a key the text edit cannot place (one in a
comment, in single quotes): the parsed result must hold the key exactly once, with the value."""
import os
import re
import shutil
import sys
import xml.etree.ElementTree as ET
from xml.sax.saxutils import quoteattr


def fail(msg):
    print(msg, file=sys.stderr)
    sys.exit(1)


def active(data, key):
    """The values of <add key=key> in appSettings, as XML reads them (comments and quoting do not matter)."""
    return [a.get("value") for a in ET.fromstring(data).find("appSettings").findall("add") if a.get("key") == key]


def main(argv):
    if len(argv) != 5:
        fail("usage: revitconfig.py <config> <backup> <key> <value>")
    path, backup, key, value = argv[1:]
    try:
        raw = open(path, "rb").read()
    except OSError:
        fail(f"no {os.path.basename(path)}")
    try:
        root = ET.fromstring(raw)
    except ET.ParseError as e:
        fail(f"{os.path.basename(path)} is not XML: {e}")
    if root.find("appSettings") is None:
        fail(f"no <appSettings> in {os.path.basename(path)}")
    text = raw.decode("utf-8-sig" if raw.startswith(b"\xef\xbb\xbf") else "utf-8")
    bom = raw.startswith(b"\xef\xbb\xbf")
    nl = "\r\n" if "\r\n" in text else "\n"
    keyre = re.compile(r'<add\s+key\s*=\s*"' + re.escape(key) + r'"\s+value\s*=\s*"([^"]*)"\s*/>')
    found = keyre.findall(text)
    if len(found) > 1:
        fail(f"{key} is in {os.path.basename(path)} more than once")
    line = f"<add key={quoteattr(key)} value={quoteattr(value)} />"
    if found and found[0] == value and active(raw, key) == [value]:
        print("unchanged")
        return
    if found:
        new, what = keyre.sub(lambda m: line, text, count=1), "changed"
    else:
        m = re.search(r"([ \t]*)</appSettings>", text)
        if not m:
            fail(f"no </appSettings> in {os.path.basename(path)}")
        ind = m.group(1) + "  "
        new, what = text[:m.start()] + ind + line + nl + text[m.start():], "added"
    data = (b"\xef\xbb\xbf" if bom else b"") + new.encode("utf-8")
    try:
        got = active(data, key)
    except ET.ParseError as e:
        fail(f"the changed {os.path.basename(path)} would not be XML: {e}")
    if got != [value]:
        fail(f"{key} in {os.path.basename(path)} is written in a way this tool does not change: edit it by hand")
    if not os.path.exists(backup):   # copied whole beside it first: a cut-off copy never passes for the original
        os.makedirs(os.path.dirname(backup), exist_ok=True)
        shutil.copy2(path, backup + ".new")
        os.replace(backup + ".new", backup)
    tmp = path + ".new"
    with open(tmp, "wb") as fh:
        fh.write(data)
    shutil.copymode(path, tmp)
    os.replace(tmp, path)
    print(what)


if __name__ == "__main__":
    main(sys.argv)

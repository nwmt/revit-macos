#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""ODIS distribution packages (manifest/app.*.xml -> pkg.*.xml) as lines for bash.

  odis.py list <dist>            all packages: name<TAB>installAs<TAB>type<TAB>file<TAB>installParams
  odis.py get  <dist> <name>...  same for the given names (in that order); a name the manifest does not list is looked
                                 up among the dependencies its packages declare (pkg.*.xml <Dependencies>, such as
                                 Geospatial Coordinate Systems under RealDWG Shared); a missing name is an error
file paths are relative to the distribution, with forward slashes. Run with python3 -I.
"""
import glob, html, os, re, sys

ATTR = re.compile(r'(\w+)="([^"]*)"')


def attrs(tag):
    return {k: html.unescape(v) for k, v in ATTR.findall(tag)}


def top(dist):
    """The <Package> tags of the distribution's manifest/app.*.xml."""
    app = glob.glob(os.path.join(dist, "manifest", "app.*.xml"))
    if len(app) > 1:   # 2021: an app.*.xml per package; app.RVT.xml lists them all
        app = [p for p in app if os.path.basename(p) == "app.RVT.xml"]
    if len(app) != 1:
        sys.exit(f"expected one manifest/app.*.xml in {dist}, found {len(app)}")
    return [attrs(t) for t in re.findall(r"<Package\s[^>]*>", open(app[0], encoding="utf-8").read())]


def packages(dist):
    for a in top(dist):
        yield row(dist, a)


def row(dist, a):
    """name, installAs, type, file, installParams of the package a <Package name= path=> tag points to."""
    pkg = open(os.path.join(dist, a["path"]), encoding="utf-8").read()
    f = re.search(r"<InstallFile\s[^>]*>", pkg)
    fa = attrs(f.group(0)) if f else {}
    return a["name"], a.get("installAs", ""), fa.get("type", ""), fa.get("file", ""), fa.get("installParams", "")


def dependencies(dist):
    """{name: row} of the packages the manifest's packages declare as dependencies, when their pkg.*.xml is there."""
    out = {}
    for t in top(dist):
        pkg = open(os.path.join(dist, t["path"]), encoding="utf-8").read()
        deps = re.search(r"<Dependencies>(.*?)</Dependencies>", pkg, re.S)
        for d in re.findall(r"<Package\s[^>]*>", deps.group(1) if deps else ""):
            a = attrs(d)
            if a.get("name") and a.get("path") and a["name"] not in out and os.path.isfile(os.path.join(dist, a["path"])):
                out[a["name"]] = row(dist, a)
    return out


def main():
    if len(sys.argv) < 3 or sys.argv[1] not in ("list", "get"):
        sys.exit(__doc__)
    cmd, dist, *names = sys.argv[1:]
    rows = list(packages(dist))
    if cmd == "get":
        by = {r[0]: r for r in rows}
        if any(n not in by for n in names):
            by = {**dependencies(dist), **by}
        missing = [n for n in names if n not in by]
        if missing:
            sys.exit("no such packages: " + ", ".join(missing))
        rows = [by[n] for n in names]
    for r in rows:
        print("\t".join(r))


if __name__ == "__main__":
    main()

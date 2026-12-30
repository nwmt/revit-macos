#!/usr/bin/env bash
# Users run the scripts with the bash 3.2 of macOS, whatever bash is first in PATH here.
rc=0
while IFS= read -r -d '' f; do
  /bin/bash -n "$f" || rc=1
done < <(git ls-files -z -- '*.sh' revit scripts/lib/cxwine scripts/setup scripts/verify .githooks ':!*.py')
python3 -I - <<'P' || rc=1
import ast, subprocess, sys
files = subprocess.run(["git", "ls-files", "-z", "--", "*.py"], capture_output=True, check=True).stdout.split(b"\0")
bad = 0
for name in filter(None, files):
    try:
        ast.parse(open(name, "rb").read(), name)
    except (SyntaxError, ValueError) as error:
        print(error)
        bad = 1
sys.exit(bad)
P
exit $rc

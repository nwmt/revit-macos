# AGENTS.md

Scripts and shims that install Autodesk Revit (Windows x64) on Apple Silicon Macs
through CrossOver. Users are architects, not Wine experts: keep the user path
simple (`./revit install <year>`) and the docs short.

## Layout
```
revit               everyday commands: ./revit <command> <year> [bottle]; install.sh does the install
install.sh          the install itself: ./install.sh <year> [bottle]; runs a fixed plan of scripts
scripts/            run-steps.sh runs the install and add-in steps (scripts/steps/) with a year's profile
                    (scripts/profiles/<year>.sh); scripts/lib/ holds the shared code; the other scripts download,
                    unpack, make the bottle and the apps, build the shims
tools/              our shims in tools/shims/<name>/ (C, llvm-mingw; built by scripts/build-shims.sh) and Python
                    helpers; users get the shims prebuilt (scripts/get-shims.sh)
versions/<year>.md  status, what works, known issues for one Revit version
docs/               troubleshooting, how it works
site/               the project page on GitHub Pages: index.html, built by site/build.sh, published by .github/workflows/pages.yml
installers/         user-supplied installers and runtimes (gitignored except README and checksums)
app/                the menu bar app: AppCore (models, engine client) and AppMain (SwiftUI) in Sources/, its tests in
                    Tests/ (app/test.sh); the scripts that fetch its tools (pinned in app/tools.sh), assemble, sign and
                    make the DMG (app/build.sh); its name, minimum macOS and repository in app/app.conf; how it works inside:
                    app/README.md
tests/              sandbox tests: revit-cli.sh, plans.sh, steps.sh, shims.sh, app.sh; test_tools.py for the Python helpers;
                    hooks.sh for the git hooks, with this project's rules in hooks.d/
.githooks/          the git hooks; this project's rules are in policy.sh
```

## Rules
- Read CONTRIBUTING.md; enable the hooks with `bash scripts/setup`, once per clone and once per worktree.
- Run `scripts/verify` before calling work done: the light checks, which also run before every push. The slow suites run
  in CI. A new light check is a `<part>.sh` in `scripts/verify.d/`.
- Do not bypass the hooks or weaken a check to make it pass; ask the owner. What the hooks allow or forbid goes
  in `.githooks/policy.sh`, with a case in `tests/hooks.d/project.sh`.
- English only; no personal data; no binaries except pictures in `docs/images/`.
  `.githooks/check-tree --tree HEAD` must pass.
- Do not change behavior when editing comments. Shell scripts must pass `bash -n`.
- Status is factual: "works" only after a real Revit run.
- One fact, one place: see "Writing docs" in CONTRIBUTING.md.
- Bottles are disposable: a broken bottle is rebuilt, not repaired. One experiment, one bottle.
- If `internal/AGENTS.md` exists locally, read it too (private working notes, not in git).

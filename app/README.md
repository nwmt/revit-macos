# The app inside

For developers. What the app does for users is in the [README](../README.md).

## The engine

`./revit` is also the engine of the app. One lock, in `~/Library/Application Support/revit-macos/`, keeps two
tasks from changing the same bottles at once, from any copy of the project and from the app. `REVIT_DATA` moves
installers, unpacked files and logs out of the project folder. With `--events <folder>` a command writes its progress as
JSON lines to `<folder>/events.ndjson`, ending with one `end` line that carries the result. `./revit status --json`,
`./revit find-installer <folder> [year] --json` and `./revit addins list <year> --json` answer the app's questions;
`./revit remove`, `rebuild`, `rollback` and `points --clear` with `--dry-run --json` say what they would delete.
`./revit cache` lists the downloaded and unpacked installer files that
can be deleted (never an installer folder of yours, nor a file an installer still reads), and `cache clear --yes`
deletes them. When a step or an action fails, its log's last lines go to the events as an error message, and the
`end` line's `reason` says when the cause was a download or the disk space.

Inside the app the engine lives in `Contents/Resources/engine` and runs read-only: it keeps installers, unpacked files
and logs in `~/Library/Application Support/<app name>`, and uses only the tools the app brings (7-Zip, cabextract,
winetricks, Python) and its own copy of the shims. Nothing it writes into a bottle or `~/Applications` points into the
app, so moving the app breaks nothing. `scripts/check-bundle.sh` checks the app's tools and shims.

The app does nothing itself that the engine does: it runs `revit` from its bundle for every question (with `--json`)
and every task. A task runs with `--events` in a new folder under `<data>/logs/runs/`, in a session of its own, so it
goes on when the app quits and the app finds it again when it opens. Cancel sends the task's process group the signal
Ctrl-C sends in Terminal, and only to a task the app started.

## Trackpad

**Trackpad in Revit** is a switch in the app's Settings, off at first. In Revit's views two fingers pan, Shift and two
fingers orbit, a pinch zooms; everywhere else scrolling stays scrolling, and mouse wheels are not touched. Wine passes
no middle button and no pinch, so a helper app inside the app, `<app name> Trackpad`, turns the trackpad's gestures
into a middle-button drag and the scroll wheel. It needs the permission in System Settings → Privacy & Security →
Device Control and Data Access, and has it alone: nothing the app or the helper starts gets it. macOS sees all of
Revit as one window, so the helper asks `./revit hittest` (our `hittest.exe` in the bottle) which Windows window is
under the cursor when a gesture starts: only Revit's views pan and zoom, lists, Properties, the Project Browser and
schedules keep scrolling. Checked on Revit 2020 and 2027; in other years the gestures stay scrolling. The helper keeps a log in
`<data>/logs/trackpad.log` (no window titles, no positions), which the diagnostic report includes.

## Opening files

`./revit open <file>` reads the year from the file's `BasicFileInfo` stream (`tools/rvtfile.py`) and sends the file only
to a Revit of that year; `--dry-run --json` gives the app the same decision. Revit answers DDE before it can take a
command and drops what comes early, so the file waits for the first `appPriv idle` in the journal of this Revit. Revit
also acknowledges a command that a dialog then swallows, so the file counts as opened when Revit holds it open or asks
about upgrading it. The app declares its own imported types for the four extensions and a second document type by
extension: when another app exports a type for `.rvt`, macOS resolves the extension to that type, and an app that
names only its own type disappears even from Open With.

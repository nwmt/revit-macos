# Terminal

Everything Launcher for RVT does, `./revit` does in Terminal: the app runs it inside. Use Terminal if you prefer it,
on macOS 26, or to script installs.

## Install from Terminal

You need what the [README](../README.md#what-you-need) lists, plus [Homebrew](https://brew.sh).

1. Open **Terminal** (Applications → Utilities). Paste each command below and press Return.
2. Install [Homebrew](https://brew.sh): paste the command from its page. It asks for your Mac login password
   (nothing appears while you type) and ends with "Next steps": run the commands listed there. Then:
   ```bash
   brew install sevenzip winetricks cabextract python3
   ```
3. Download this project into your home folder:
   ```bash
   git clone https://github.com/nwmt/revit-macos.git
   cd revit-macos
   ```
4. Put the Revit installer and the extra files into `installers/` ([what goes where](../installers/README.md)).
   To open the folder in Finder: `open installers`
5. Install, for example Revit 2025:
   ```bash
   ./revit install 2025
   ```

The script first checks everything and tells you what is missing. Then it installs Revit and all fixes into a
**bottle**: a separate Windows environment that CrossOver keeps for one Revit version. The bottle for Revit 2025 is
named `rvt2025-a`. This takes 10–30 minutes, plus the time to download Revit (11–15 GB) for 2024 and newer. Keep the
Mac plugged in and Terminal open.

Revit appears in the Applications folder of your home folder (in Finder: Go → Home → Applications), for example
**Revit 2025 (rvt2025-a)**. Revit 2026 and older also get Revit Viewer there; Revit 2027 has no Viewer mode.

## Commands

Run them in Terminal, in the project folder. In a new Terminal window, first type `cd revit-macos`.

| Command | What it does |
|---|---|
| `./revit install 2025` | Install Revit 2025 |
| `./revit check 2025` | Before an install: check what it needs, change nothing |
| `./revit doctor 2025` | Check an installed Revit, its bottle and this Mac; change nothing |
| `./revit start 2025` | Start Revit (`--viewer`: Revit Viewer), or do nothing when it runs or is starting |
| `./revit stop 2025` | Quit a Revit that hangs |
| `./revit open <file>` | Open a `.rvt`, `.rfa`, `.rte` or `.rft` in the Revit it was saved in ([more](#opening-files)) |
| `./revit recent 2025` | List the files Revit opened last |
| `./revit status` | List the Revit bottles and restore points on this Mac |
| `./revit addins 2025` | Add RevitLookup and pyRevit, with the fixes add-ins need (2020, 2023–2027) |
| `./revit addins 2025 --only pdfprinter` | Add only the add-ins named (comma-separated), here the **Revit PDF** printer. It needs Ghostscript: `brew install ghostscript` |
| `./revit addins list 2025` | List the add-ins for Revit 2025 |
| `./revit set 2027 <setting>` | Change a setting of one Revit ([settings](#settings)) |
| `./revit gdrive warm 2025 "G:\Shared drives\Team"` | List a folder on G: and its subfolders once, so Revit's Open dialog does not wait on each (`--depth 2` for more levels) |
| `./revit mcp 2027` | Connect an AI assistant to a running Revit ([how](mcp.md)) |
| `./revit agent-view 2027` | Make the running Revit visible to computer use tools, until it quits |
| `./revit cleanup` | Close programs Wine or the app left running (`--dry-run` lists them; `--all` closes all of Wine, Revit too, without saving) ([more](troubleshooting.md#programs-keep-running-after-revit-quit)) |
| `./revit logs 2025` | List the newest logs |
| `./revit debug 2025` | Start Revit and record a log |
| `./revit report 2025` | Make a report for a GitHub issue, with personal data removed |
| `./revit rebuild 2025` | Keep a restore point, delete the bottle and install Revit again |
| `./revit update 2025 --from ~/Downloads/Revit2025` | Rebuild from a newer Revit installer |
| `./revit rollback 2025` | Bring the bottle back from its newest restore point (`--to <id>`: an older one) |
| `./revit points 2025` | List the bottle's restore points (`--clear old` keeps the newest, `--clear all` deletes all) |
| `./revit remove 2025` | Delete Revit, its bottle and its apps |
| `./revit find-installer ~/Downloads/Revit` | Say which Revit installer a folder holds (add a year if it holds several) |
| `./revit link-installer 2025 ~/Downloads/Revit` | Use that folder instead of `installers/revit2025/`; then run `./revit install 2025` |
| `./revit cache` | Show or clear installer files |

`rebuild`, `update` and `remove` show what they delete and ask you to type the year first.

## Settings

`./revit set <year> <setting>`. The app has them too, except `extras` and `network`.

| Setting | What it does | Revit |
|---|---|---|
| `retina=off` | Retina off for faster views; `retina=compact`: smaller text, more room; `retina=on` | 2020, 2027 |
| `keys=windows` | Cmd works as Alt again; `keys=mac` brings the Mac keys back | 2020, 2027 |
| `theme=dark`, `theme=light` | One theme instead of the Mac's; `theme=mac` follows the Mac again | 2027 |
| `steel=off` | Open models with links faster, without the steel connection tools; read [Revit 2027](../versions/2027.md) first: a model can stop opening (`steel=on` brings it back). On 2020 and 2021 it fixes views and prints with steel connections ([2020](../versions/2020.md), [2021](../versions/2021.md)) | 2020, 2021, 2027 |
| `extras=on` | Bring back the built-in add-ins a 2027 install leaves off: energy and structural analysis, Worksharing Monitor, FormIt and the cloud ones (Forma, Autodesk Assistant, carbon analysis, cloud rendering, Twinmotion); `extras=off` turns them off again | 2027 |
| `network=offline` | Revit without internet: Revit and what it starts (licensing, sign-in) reach only this Mac. Start Revit once with internet first; `network=online` turns it back ([more](how-it-works.md)) | 2027 |
| `gdrive=off` | Change G: from Google Drive: `gdrive=auto` (the one account on this Mac), `gdrive=<email>` (one of several), `gdrive=off`; `gdrive_names=ru` adds the folder names of a Russian Windows ([more](troubleshooting.md#google-drive)) | all |

Revit 2024 and newer start with anti-aliasing off (Revit runs better without it). Revit 2024–2026 get the Mac's
light or dark look once, at install: change it in Revit's Options, or pick it at install:
`REVIT_THEME=dark ./revit install 2025` (or `light`).

## Opening files

`./revit open <file>` opens a file in the Revit it was saved in, or in that Revit if it is already running. It never
upgrades a file: with no Revit of that year it opens nothing. `--copy-for 2027` opens a copy beside the file in a newer
Revit; it refuses a file that uses worksharing: open that one in the newer Revit with **Detach from Central**.
`--bottle <bottle>` picks a bottle.

With Launcher for RVT, a double click in Finder does the same. If the file's Revit is not on this Mac, the app says
which one saved it and offers to add that Revit or to open a copy in a newer one. If another app opens Revit files on your
Mac: Get Info on a file, Open With, Launcher for RVT, Change All.

## Updating

- **This project:** `git pull`. Your installed Revit keeps working. New fixes reach it after `./revit rebuild 2025`.
- **A newer Revit update (2024 and newer):** each Create Installer file names one Revit update. Download a new
  one from your Autodesk Account into a folder of its own, then in the app choose Advanced > Update Revit, or run
  `./revit update 2025 --from <that folder>`. It shows what changes, keeps a restore point, unpacks the new installer
  and installs it, downloading what the installer names. Old installer files in `installers/revit2025` move to
  `installers/revit2025.old`. Roll back brings back the bottle, not the unpacked installer files.
- `rebuild`, `update` and `remove` reset Revit's settings and add-ins in the bottle. Your projects in Documents
  stay, unless the command says that Documents is not linked to your Mac: then copy them out first.

## Restore points

Before it deletes the bottle, `rebuild` keeps an APFS copy of it, with your settings, add-ins and sign-in. If the new
install is worse, `./revit rollback 2025` brings the old bottle back. The copy costs almost nothing at first, but after
`rebuild` it holds the old bottle's disk space, up to its full size, until you delete it: `./revit status` shows the
size, `./revit points 2025 --clear old` deletes all but the newest. Points are deleted only by that command and by
`./revit remove`. Without an APFS volume or with too little free space, `rebuild` says so and asks; `--no-point` skips
the copy.

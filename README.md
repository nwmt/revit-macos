# Revit on Apple Silicon Macs

Run Autodesk Revit for Windows on a Mac with [CrossOver](https://www.codeweavers.com/crossover).
No virtual machine, no Windows installation. Revit 2020, 2021 and 2023–2027 run; 2022 is not tested yet.

**[Download Launcher for Revit](https://github.com/nwmt/revit-macos/releases/latest/download/Launcher-for-Revit.dmg)**:
the app installs Revit, starts it, opens your Revit files from Finder and keeps each version healthy.

New here? The [project page](https://nwmt.github.io/revit-macos/) is a short introduction.

![Revit 2027 on a Mac with Autodesk's Snowdon Towers sample open in a 3D view](docs/images/revit-2027-on-mac.jpg)

## What you need

- A Mac with Apple Silicon (M1 or newer) and macOS 27, with up to 60 GB of free disk space, depending on the version
  ([sizes](installers/README.md#disk-space)).
- [CrossOver](https://www.codeweavers.com/crossover). It is paid, with a free trial.
- Your own Revit license and installer from your Autodesk Account
  ([which file](installers/README.md#revit-installer)). Installing Revit accepts Autodesk's license agreement on your
  behalf: read [Autodesk's General Terms](https://www.autodesk.com/company/terms-of-use/en/general-terms) first.

## Install

1. Open the DMG and drag **Launcher for Revit** to Applications. Start it from there.
2. The app is not signed by Apple yet, so the first time macOS refuses to open it. Open System Settings → Privacy &
   Security and choose **Open Anyway**.
3. In the app choose **Add Revit version**. It checks this Mac, installs Rosetta 2 if it is missing, asks for the folder
   with your Revit installer and installs Revit with all fixes.

This takes 10–30 minutes, plus the time to download Revit (11–15 GB) for 2024 and newer. Keep the Mac plugged in.

Revit appears in the app and in the Applications folder of your home folder, for example **Revit 2025 (rvt2025-a)**.
`rvt2025-a` is its **bottle**: a separate Windows environment that CrossOver keeps for one Revit version.

Prefer Terminal, or on macOS 26? See [Terminal](docs/commands.md).

## First launch

- **Revit 2020, 2021, 2023:** sign in in Revit's own window. If Revit then hangs on the splash screen, quit it and
  start it again.
- **Revit 2024 and newer:** Revit opens the Autodesk sign-in page in your browser. After you sign in, the browser
  asks which app should open the link. Choose **Autodesk Sign-In (rvt2025-a)**, named after the bottle.

Your files: the Documents folder in Revit is your Mac's Documents folder. Files saved anywhere else on the bottle's
C: drive are deleted when the bottle is rebuilt or removed. Before that the app shows what goes: if it says that
Documents is not linked to your Mac, copy your files out first.

## Which versions work

| Revit | Status | Tested on |
|---|---|---|
| [2020](versions/2020.md) | ✅ Works | 2020.2 |
| [2021](versions/2021.md) | ✅ Works | 2021.1.2 |
| 2022 | Not tested | |
| [2023](versions/2023.md) | ✅ Works | 2023.0 |
| [2024](versions/2024.md) | ✅ Works | 2024.3.6 |
| [2025](versions/2025.md) | ✅ Works | 2025.5 |
| [2026](versions/2026.md) | ⚠️ Mostly works | 2026.5 |
| [2027](versions/2027.md) | ✅ Works | 2027.3 |

- **Works:** the everyday basics work: sign-in, open and save, modeling, views and 3D, Materials, printing to PDF,
  common exports. What is left are minor issues with workarounds, listed on the version's page.
- **Mostly works:** Revit runs and modeling works, but some important features are broken or not tested yet.

Worksharing works on Revit 2027 with the central model on the same Mac. Network drives, Autodesk Construction Cloud
and the other versions are not tested.

Tested on an Apple M5 MacBook (16 GB), macOS 27.3, CrossOver 26.3. Modeling takes about 1.3–2× as long as on a
fast Windows PC ([benchmarks](docs/benchmarks.md)).

## More

- **Something broke?** [Troubleshooting](docs/troubleshooting.md), by what you see.
- **Terminal, settings, updates, restore points:** [Terminal](docs/commands.md).
- **Google Drive:** with Google Drive for desktop on the Mac, the bottle gets `G:` as on Windows, so links to
  `G:\Shared drives\…` in projects from Windows open ([more](docs/troubleshooting.md#google-drive)).
- **AI assistants:** connect Claude, Cursor and others to a running Revit ([how](docs/mcp.md)).
- **How it works:** CrossOver, bottles and the fixes ([how it works](docs/how-it-works.md)).
- **Tried it on your Mac?** Please [open a test report](../../issues/new?template=test-report.yml), whether it
  works or not.

## License

[MIT](LICENSE). This is an independent project, not affiliated with Autodesk. Autodesk does not support Revit on
macOS. The project ships no Autodesk or Microsoft files: you use your own Revit installer and license. Which
Microsoft components an install puts into the bottle, and where each comes from:
[Microsoft components](docs/how-it-works.md#microsoft-components). Autodesk and Revit are trademarks of Autodesk, Inc.

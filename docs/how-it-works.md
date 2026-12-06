# How it works

Revit is a Windows x64 program. On an Apple Silicon Mac it runs like this:

- **CrossOver** (a commercial build of Wine) runs Windows programs on macOS. Rosetta 2 translates the x86 code.
  Direct3D 11 goes to Metal (D3DMetal). Direct3D 9 goes through DXVK.
- **One bottle per Revit version.** A bottle is a self-contained Windows 10 environment. A broken bottle is never
  repaired, only rebuilt from scratch.
- **No Autodesk installer.** Autodesk's `Setup.exe` / ODIS installer does not run well under Wine. We unpack the
  download and install the MSI packages directly, one by one, in the order Autodesk's own manifests list them.
  From 2025 on, most of Revit ships as ADIX packages, which we unpack ourselves.
- **Small fixes ("shims") where Wine falls short.** Each one fixes one specific failure. Their sources are in
  `tools/shims/`; GitHub Actions builds them for each release, and `./revit install` downloads that build, checksum-checked.
  A clone whose shim sources differ from the release builds them itself. No Autodesk files are redistributed, and
  no Autodesk EXE or DLL is changed: fixes inside Revit's own DLLs are made in memory by `tools/shims/rvtfix`. In
  Revit 2027 one setting is added to Revit's configuration file, `Revit.exe.config` (step `cfgcache`). The steps
  below do change Revit's settings and add-ins, but not Autodesk's installer packages.

## What ./revit install does

1. Checks the Mac, CrossOver, the Homebrew tools and the files in `installers/`, and lists everything that is missing.
2. Downloads our prebuilt shims from the project's GitHub release, and the Microsoft runtimes the version needs
   ([Microsoft components](#microsoft-components)).
3. Downloads Revit and its update from your Create Installer file (2024 and newer).
4. Unpacks the installer on the Mac.
5. Creates the bottle.
6. Runs the steps below.
7. Creates the **Autodesk Sign-In** app for the sign-in link (2024 and newer).
8. Creates the Revit app in `~/Applications`, and the Revit Viewer app when the installer made its Start Menu
   shortcut (2026 and older).

Each install and `./revit addins` run adds one line to `revit-macos/runs.ndjson` in the bottle: the steps, the result,
the CrossOver build, the project version, the shims, the Revit build the installer names and the unpacked installer
folder the steps read. `./revit doctor` reads it. `./revit remove`, `./revit cache` and `--reextract` keep an unpacked
folder while another bottle of its year may install from it: its record names that folder, or does not say (no install
record, or one from before that field).

The Revit app and `./revit debug` start the bottle's Wine server (wineserver) first, through `scripts/watch-server.pl`
(the app runs a copy in the bottle's `revit-macos` folder). It writes the server's messages to
`revit-macos/wineserver.log` and how the server ended to `wineserver.last`. `./revit doctor` says when it ended
unexpectedly, and `./revit report` includes both files.

## Steps

In install order. Normal install steps have "—" in What breaks.

| Step | What breaks | What we do | Versions |
|---|---|---|---|
| `vc` | — | Microsoft Visual C++ runtimes | all |
| `fonts` | — | Core fonts and MSXML 6 (winetricks) | all |
| `netfx` | The .NET Framework 4.8 installer refuses to run on "Windows 10" | Real .NET Framework 4.0 first, then 4.8 from Revit's installer as Windows 7 | 2021, 2023, 2024 (2020: 4.7 the same way) |
| `dotnet` | Revit 2025 and newer run on .NET 8 or 10 | Every .NET runtime Revit's installer ships | 2025, 2026, 2027 |
| `licensing`, `svcshim` | Licensing service does not start as a Windows service | Install Autodesk licensing; a small wrapper service runs it | all |
| `adsso`, `ssoenv` | Sign-in window loads forever with GPU drawing | Install the AdSSO sign-in window; run it without GPU | 2020, 2021, 2023 |
| `idmgr` | — | Autodesk Identity Manager: sign-in through your Mac's browser | 2024+ |
| `rcl`, `ret`, `materials`, `samples` | — | Revit content and extensions, the material library, sample projects | 2020 |
| `rvt` | Autodesk installer (ODIS); Revit's MSI fails if the licensing service does not answer | Install Revit's MSI directly. We run its licensing-service check first and stop with that check's log if it fails. For 2024 the update, a patch to that MSI, is applied while installing it | all |
| `pkgs` | Autodesk installer (ODIS); Steel Connections puts its language files into a wrong folder | Install the other packages directly; move those files into Revit's folder. 2027: also Geospatial Coordinate Systems, which the manifest lists only as a dependency of RealDWG Shared (without it Revit has no GIS coordinate systems), and of the interface languages in Revit's folder only English, Russian and the one chosen (`REVIT_LANG`), 770 MB less | 2023+ |
| `asc` | "Autodesk Shared Components bundle is missing" on start | Install the Shared Components bundle ourselves | 2026+ |
| `revitini` | 2024, 2025: "Cannot load the required component Autodesk RealDWG Shared", Revit closes. 2027: "Default family templates is empty or invalid" | In `Revit.ini`: where RealDWG is, the language section; defaults for new users (anti-aliasing off; 2024–2026: the theme to match the Mac; 2027: no My Insights tab and no cloud project creation on Home, no cloud parameters service) | 2024+ |
| `cfgcache` | 2027 without internet: Home never finishes loading and the window stops answering (Revit waits for its cloud config from Autodesk) | One setting in `Revit.exe.config` (`ConfigCacheFolder`): Revit keeps a copy of that config in the bottle and uses it when the download fails. The original file stays in `revit-macos/backup` in the bottle | 2027 |
| `register` | — | Register Revit with Autodesk licensing, as Autodesk's installer does | all |
| `ncryptshim` | Crash on start and on save (signature check) | Own `ncrypt.dll` for Revit | all |
| `wbemshim` | Crash on New Project and in Options (system info query) | Own WMI wrapper | 2020, 2021, 2023, 2024 |
| `webview2` | Built-in web pages fail (old browser runtime) | Install a current WebView2 runtime | 2024+ |
| `d3d9dxvk` | UI, Dynamo and Direct3D 9 panels hang or are unreliable | DXVK for Direct3D 9 | all |
| `richedit` | Text in views and dialogs fails; crash on text when creating a project | Microsoft RichEdit DLLs for Revit | 2021, 2023, 2024 |
| `tlbpin` | Creating views with text is 2–3× slower | Cache for a type library | 2021, 2023, 2024 |
| `wineriched` | — | Checks that every text DLL in the bottle is Wine's own: Revit 2020 and 2025–2027 use no Windows files for text, and their text fixes are in `tools/shims/rvtfix`. A Microsoft one found stops the install | 2020, 2025–2027 |
| `warpshim` | Materials dialog does not open; its previews crash (`AdPreviewGenerator.exe`) | Software D3D11 device → normal device, through `tools/shims/rvtfix`, in Revit and in the preview process (loaded there by `tools/shims/wv2fix`) | all |
| `gdoff` | Generative Design error on start | Turn the add-in off | 2023+ |
| `rvtfix` | Start screen blank or white; 2026+: the browser uses about 60% CPU and the view is slow; crash when opening a view (a Windows function Wine lacks); 2027: Dynamo crashes when its start window closes; 2027: maximize on a second display puts Revit on the main display; 2027: the Project Browser goes blank when panels repaint (a theme change); 2027: light patches in the status bar in the dark theme; 2027: orbiting in the Textures visual style is slow; 2027 on macOS 27: dialogs move in jumps when dragged by their title bar; 2027 on Retina: Properties and Project Browser squeezed into a corner when a file is opened after the last one closed; 2020 with pyRevit: some models close Revit while opening; 2020: "Virtual Memory - High Usage" after every start; Revit PDF printer: file names lose letters the bottle's code page lacks (Cyrillic in an English bottle) | Browser draws inside Revit, with flags that make it draw; the missing function answered in memory; the browser's window is moved out before Revit destroys the window it sits in; Revit's maximized position for a second display is moved onto that display; the windows that hold a browser panel are made opaque, so repainting panels no longer paint over it; in the dark theme the status bar's background is Revit's dark color, not Wine's light visual style; the size and format of each texture, which Revit reads from the image file on every frame, are kept for 2 seconds; while a dialog is dragged it has no owner, so macOS does not move it as a child window; the hidden window WPF parks the panels in gets Revit's DPI setting; the browser engine pyRevit loads no longer changes Revit's sort order of text; Revit's check of memory use answers that all is well; a print job with such a name runs under a label, and the PDF printer finds the name in Unicode by it | 2020, 2023+ (2021: for `warpshim`) |
| `wv2fix` | The built-in browser (WebView2) crashes on clicks and resizes | Own `version.dll` in the browser process | 2024+ |
| `downloads` | Insert → Load Autodesk Family stops at 100%: the browser saves the family into Downloads first, and macOS does not let it list the Mac's `~/Downloads` | Windows' Downloads folder moves into the bottle; the Mac's folder is not touched | 2026, 2027 |
| `retina`, `mackeys` | Text and drawings are blurry on a Retina screen; Cmd works as Alt, so Cmd+S opens a ribbon tab | Retina mode at 192 DPI; Cmd works as Ctrl, left Option as Alt. `./revit set` turns them off | 2020, 2027 |
| `gdrive` | Projects from Windows link files on Google Drive's `G:` (`G:\Shared drives\…`), which the bottle does not have | With Google Drive for desktop on the Mac, `G:` in the bottle holds `My Drive`, `Shared drives` and `Other computers`, as on Windows, linked to the Mac's Google Drive folder; other names for them can be added (`gdrive_names=ru`: the names a Russian Windows gives them). Set up when the bottle is made, before Wine first starts (Wine lists only the drives it found then); `./revit set` changes it. Nothing is written to Google Drive | all |
| `theme` | Revit keeps the theme it got at install: Wine does not pass the Mac's light or dark look to Windows | Revit follows the Windows theme. Our `themeset.exe` in the bottle sets it to the Mac's look before the Revit app starts Revit, and the menu bar app sets it again when the Mac's look changes; Revit repaints. `./revit set 2027 theme=dark` keeps one theme | 2027 |
| `steel` (`./revit set 2020 steel=off`, `./revit set 2027 steel=off`; on by default) | 2027: models with links wait for SQL LocalDB, which does not run in the bottle. 2020: a view with steel connections closes Revit, because the add-in's database connection fails under Wine | Off moves the two Steel Connections `.addin` manifests to `revit-macos/steel-off` in the bottle, on puts them back; a later package delivery keeps off. No Autodesk EXE or DLL changes. Revit's add-in settings do not cover built-in add-ins | 2027 |
| `network` (`./revit set 2027 network=offline`; online by default) | — | Offline: the Revit app and `./revit debug` start the bottle under macOS `sandbox-exec` (`scripts/offline-start.sh`), which refuses every connection except to this Mac itself; Revit, sign-in, licensing and the web panels inside Revit reach nothing outside. Needs one start with internet first (step `cfgcache`). Not covered: names are still looked up (DNS); a proxy or VPN client listening on this Mac would be a way out; `./revit test`, `./revit mcp`, opening a file from Finder and the menu bar app start programs of their own, which need no internet, outside the limit; so does the Autodesk Sign-In app, which a sign-in in the browser opens. A mode file that says anything but `online` counts as offline; the Revit app shows a dialog when its part for this is missing. `./revit rebuild` and `update` make a bottle that is online again | 2027 |
| `extras` (`./revit set 2027 extras=on`; off by default) | — | Built-in add-ins for work not done here or that need Autodesk's cloud: energy and structural analysis, Worksharing Monitor, FormIt, Forma, Autodesk Assistant, carbon analysis, cloud rendering, Twinmotion (`EXTRAS` in the profile). Off moves their `.addin` manifests to `revit-macos/extras-off` in the bottle, on puts them back; a later package delivery keeps off. No Autodesk EXE or DLL changes | 2027 |
| `pdfprinter` (an add-in: `./revit addins <year> --only pdfprinter`) | No printer, so Print and Page Setup do not open | **Revit PDF** printer: PostScript → Ghostscript → PDF in `~/Documents/Revit-PDF` | 2020, 2021, 2023–2025 (2026: not tested) |
| `dynamo` | Dynamo's 3D preview draws black squares, lags or crashes | Dynamo without hardware acceleration and background preview; 2027: Dynamo does not wait on its start window, which stays white | 2020, 2021, 2023–2025, 2027 |
| `revitmcp`, `revitmcp_experimental` (an add-in: [docs/mcp.md](mcp.md)) | Autodesk's MCP Server finds Revit by listing named pipes, which Wine cannot list; its add-in quits without Autodesk analytics (ADP) | The server's MSI, and ADP from Revit's installer, only with this add-in. `./revit mcp` starts the server through our launcher (`tools/shims/mcphost`), which loads `tools/shims/mcppipes` into it: the pipe listing reads a folder of marker files that the launcher keeps from the names of Revit's open pipes | 2027 |
| `pythonmcp` (an add-in: [docs/mcp.md](mcp.md)) | The MCP server for Revit (Python) does not run on Revit 2020's pyRevit 4.8: Routes drops the request headers its pairing needs and lets two requests overwrite each other, and the extension's code does not load on IronPython 2. Its client needs Windows to read the pairing | The extension with our fixes for IronPython 2; pyRevit 4.8's Routes with the headers and one Revit request at a time (`tools/pyrevit48`), on 127.0.0.1 only; its client on the Mac in a Python of its own. `./revit mcp --server python` reads the pairing with `tools/shims/dpapi` | 2020 |
| `urlhandler` | macOS does not know the link that returns from the browser to Revit: "Opening product" and nothing happens | The **Autodesk Sign-In** app passes the link into the bottle | 2024+ |

Some fixes were carried over from another version as they are, without checking that this version still needs them.

## Microsoft components

The project ships no Microsoft files. `./revit install` puts these into the bottle:

| Component | Comes from | Step |
|---|---|---|
| Visual C++ runtimes; .NET Framework 4.7 (2020) and 4.8 (2021, 2023, 2024); .NET 8 and 10 (2025+) | Revit's installer, which ships them | `vc`, `netfx`, `dotnet` |
| .NET Framework 4.0 (2020, 2021, 2023, 2024) | Microsoft's offline installer from Microsoft's download server: the same file and checksum winetricks uses | `netfx` |
| WebView2 runtime (2024+) | Microsoft's installer for the newest build, from Microsoft's download link; if that download fails, the older one in Revit's installer | `webview2` |
| Core fonts, MSXML 6 | winetricks downloads them from their usual sources | `fonts` |
| `riched20.dll`, `usp10.dll` (2021, 2023, 2024); `msftedit.dll` (2023, 2024) | The Windows 7 SP1 update package (KB976932) from Microsoft's download server: the same file and checksum winetricks uses | `richedit` |
| `msls31.dll` (2021, 2023, 2024) | A 64-bit Windows 7 or 10 PC with a Windows license ([what you need](../README.md#what-you-need)) | `richedit` |

The last two rows are parts of Windows, not runtimes made for redistribution. Microsoft's license terms for Windows
apply to them.

## Add-ins

`./revit addins` installs RevitLookup and pyRevit (its usage reports and update checks written as off), then the steps below. Each add-in is a file in `scripts/addins/`
(name, the files per year with their URL and SHA-256, the step that installs it, its EULA); `--only` picks add-ins from
there and adds the steps they need.

| Step | What breaks | What we do |
|---|---|---|
| `trust` | Revit asks "This signed add-in has been found" on every start: under Wine it cannot save **Always Load** | Trust the add-ins' publishers ahead, as **Always Load** would |
| `wpfsw` (2023–2027) | Black rectangles across Revit after add-ins load | WPF draws in software; `wpfhw` turns it back |
| `enscape` (not by default; 2020) | Pressing Start in Enscape 3.4.4 crashes Revit; once past that, black models, a hang when its window is resized, and keys and mouse that do not move the view | Install Enscape with a `System.ValueTuple` that fits .NET 4.7; `tools/shims/vkshim` as `vulkan-1.dll` in `system32`, loaded by Revit.exe only; Metal argument buffers and synchronous queue submits in MoltenVK, set in the bottle's environment |
| `enscape` (not by default; 2027) | Enscape 4.18 turns down the Mac GPU, and its license check cannot read the computer ID (no `wminet_utils.dll`); then its menus hang it, Asset Library stays blank, and the Chaos sign-in and Asset Library services do not start | Install Enscape without its UI, for Revit only and with its usage reports off by default; `wminet_utils.dll` (for the computer ID) from the .NET 4.8 installer Enscape ships; for `Enscape.RendererHost.exe`: `tools/shims/vkshim` as `vulkan-1.dll`, no `d3d11` (its interface draws in software), `tools/shims/wv2fix` loading `tools/shims/rvtfix` for its browser; the MoltenVK settings as for 2020; the two Chaos services through `tools/shims/svcshim` |
| `enscape-off` (not by default) | — | Remove the Enscape manifest so Enscape does not load; `enscape-on` restores it |

## For the menu bar app

`./revit` is also the engine of the menu bar app. One lock, in `~/Library/Application Support/revit-macos/`, keeps two
tasks from changing the same bottles at once, from any copy of the project and from the app. `REVIT_DATA` moves
installers, unpacked files and logs out of the project folder. With `--events <folder>` a command writes its progress as
JSON lines to `<folder>/events.ndjson`, ending with one `end` line that carries the result. `./revit status --json`,
`./revit find-installer <folder> --json` and `./revit addins list <year> --json` answer the app's questions;
`./revit remove`, `rebuild`, `rollback` and `points --clear` with `--dry-run --json` say what they would delete, and `./revit import msls31 <file>`
copies the one Windows file the app asks for. `./revit cache` lists the downloaded and unpacked installer files that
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

**Trackpad in Revit** (a switch in the app's Settings, off at first): in Revit's views two fingers pan, Shift and two
fingers orbit, a pinch zooms; everywhere else scrolling stays scrolling, and mouse wheels are not touched. Wine passes
no middle button and no pinch, so a helper app inside the app, `<app name> Trackpad`, turns the trackpad's gestures
into a middle-button drag and the scroll wheel. It needs the permission in System Settings → Privacy & Security →
Device Control and Data Access, and has it alone: nothing the app or the helper starts gets it. macOS sees all of
Revit as one window, so the helper asks `./revit hittest` (our `hittest.exe` in the bottle) which Windows window is
under the cursor when a gesture starts: only Revit's views pan and zoom, lists, Properties, the Project Browser and
schedules keep scrolling. Checked on Revit 2020 and 2027; in other years the gestures stay scrolling. The helper keeps a log in
`<data>/logs/trackpad.log` (no window titles, no positions), which the diagnostic report includes.

`./revit open <file>` reads the year from the file's `BasicFileInfo` stream (`tools/rvtfile.py`) and sends the file only
to a Revit of that year; `--dry-run --json` gives the app the same decision. Revit answers DDE before it can take a
command and drops what comes early, so the file waits for the first `appPriv idle` in the journal of this Revit. Revit
also acknowledges a command that a dialog then swallows, so the file counts as opened when Revit holds it open or asks
about upgrading it. The app declares its own imported types for the four extensions and a second document type by
extension: when another app exports a type for `.rvt`, macOS resolves the extension to that type, and an app that
names only its own type disappears even from Open With.

## Our shims in tools/

| Tool | What it fixes |
|---|---|
| `tools/shims/svcshim` | Autodesk licensing service does not register as a Windows service under Wine. The shim runs as the service and keeps the real one running (for Revit 2020 from the licensing service's version folder: that service takes its version from the folder's name). For Enscape 4.18 (2027) it runs Chaos sign-in and Asset Library as services, so they start with the bottle. |
| `tools/shims/ncryptshim` | Revit crashes on start and on save: Wine cannot import or sign with Revit's ECDSA key. The shim does it through Wine's bcrypt. |
| `tools/shims/wbemshim` | Revit crashes on New Project and in Options: Wine's WMI handles only one async query at a time. The shim runs them one by one. |
| `tools/shims/tlbpin` | Views with text are 2–3× slower: RichEdit reloads a type library for every text element. The shim caches the type library. |
| `tools/shims/d3dwp` | Materials dialog does not open: it asks for a software D3D11 (WARP) device that D3DMetal lacks. The shim gives it the normal device. |
| `tools/shims/rvtfix` | Revit 2026+: crash from a drag-and-drop call on the browser's window, and white web panels with high CPU. Revit 2023–2025: blank start screen (CefSharp). Revit 2023+: crash when opening a view (a Windows function Wine lacks). The shim fixes the call, adds browser flags, answers the missing function and points Revit's graphics DLL at `tools/shims/d3dwp`, all in memory: Revit's files stay as installed. Revit 2027: maximize on a second display puts Revit on the main display; the shim moves the position Revit gives for that display onto it. Revit 2027: the Project Browser goes blank when panels repaint; the shim makes the windows that hold a browser panel opaque. Revit 2027 in the dark theme: Wine fills the status bar's background with its light visual style; the shim fills it with Revit's dark color. Revit 2027 in the Textures visual style: on every frame Revit opens each texture image to read its size and format, and under Wine each file access costs much more; the shim keeps the answer for 2 seconds. Revit 2027 on macOS 27: Wine makes each dialog a child window of Revit's, and macOS moves a child window dragged by its title bar about once a second; the shim takes the dialog's owner away while it is dragged and gives it back when the mouse is released. Revit 2027 on Retina: with no project open, WPF parks the panels in a hidden window without DPI scaling, Wine gives them that window's setting, and the windows created there stay at the wrong scale; the shim gives the hidden window Revit's setting. Revit 2020 with pyRevit: its output window loads Wine's browser engine, which sets the C library's locale for the whole process, and Revit then reads some models wrong and closes; the shim lets that engine read the locale, not change it. Revit 2020: Revit compares the memory set aside for it with the Mac's RAM, and Wine reports all the address space it reserved, 40 GB and more; the modal warning then blocks Revit, an AI assistant too. The shim makes that check answer that memory is fine; `RVTFIX_PAGING` set and empty turns this off. Revit PDF printer: Wine writes the document name in the bottle's code page, which turns letters it lacks (Cyrillic in an English bottle) into `?`; the shim starts such a job under a short label and keeps the name in Unicode in `C:\rvt-pdf\titles.txt`, where the printer's script finds it by that label; `RVTFIX_PDFTITLE` set and empty turns this off. Enscape 4.18 (2027) gets the same browser flags for its Asset Library. Revit 2020 and 2025–2027 draw and edit text with Wine's own RichEdit: Revit's text engine calls text object model (TOM) methods that Wine leaves unimplemented, and formatting it applies only for a moment stays in the text; the shim answers those methods for Revit's own documents, with lists and indents read from the paragraph, and keeps that formatting out of the text. Revit sets a bulleted list by its bullet character, which Wine draws and saves as numbers; the shim gives Wine a bullet instead (Wine's dot is a little larger). Revit saves in the model the formatted text RichEdit writes out, and Wine writes indents swapped, a smaller size and added line spacing and drops the tab step; the shim corrects that output. Wine also gives the line's bottom where the baseline is asked for, moves a word down when the line's edge falls on the space after it and rounds the zoomed font size down, so notes wrapped and lined up differently in exports; the shim answers these as Microsoft's RichEdit does. Wine also keeps a style's letter widths after a zoom, which Revit applies on a Retina screen, so text came out squeezed; the shim has Wine measure them again. Wine also measured a zoomed note at the unzoomed width (notes grew taller), drew opaque notes without their background and lost the new item after Enter at the end of a numbered list item (the editor closed with an assertion); the shim measures, clips and lays the note out again as Microsoft's RichEdit does. Revit keeps every text editor it makes, on Windows too, and Wine keeps up to ten fonts for each, so a long PDF export ran out of GDI objects; the shim gives Wine's RichEdit one shared font for each description, as Microsoft's RichEdit does. `RVTFIX_RICHEDIT` set and empty turns this off. All years: long edits check the mouse hundreds of thousands of times, and while the mouse is still each check asks macOS (~12 us instead of under 1 us); the shim reuses the cursor position for 10 ms, for a thread of the same DPI awareness; `RVTFIX_CURSOR` set and empty turns this off. |
| `tools/shims/wv2fix` | Revit 2024+: the built-in web browser (WebView2) crashes on clicks and resizes. The shim flushes pending drawing before such window changes and skips changes that change nothing. In Enscape 4.18 (2027) it loads `tools/shims/rvtfix` as soon as Enscape starts. |
| `tools/shims/vkshim` | Enscape 3.4.4 in Revit 2020 and 4.18 in 2027: Enscape turns down the Mac GPU (it asks for a Windows memory-sharing extension and a blend feature that MoltenVK lacks), creates a query type that MoltenVK refuses, and under Wine its view never gets the keyboard focus. The shim reports the missing pieces, gives it a query type MoltenVK has, and on a click activates Enscape's view as Windows does. DXVK, which draws Revit's own interface, sees Vulkan unchanged. |
| `tools/shims/dpapi` | The MCP server for Revit (Python) keeps its pairing secret encrypted for the Windows user (DPAPI), and its client runs on the Mac. The shim decrypts it inside the bottle once per connection; the secret goes to the client through a pipe, never to a file. |
| `tools/shims/revitopen` | Nothing on the Mac can hand a file to a running Revit. It sends Revit the DDE command Windows sends, `[open("<path>")]`, and starts nothing, so `./revit open` never makes a second Revit. It runs by its Mac path, nothing is copied into the bottle |
| `tools/shims/hittest` | macOS sees Revit as one window and Wine tells no other process which Windows window is under the cursor. For the app's trackpad gestures it answers, for a point, the window there and its parents (class and title), until Revit ends. |
| `tools/shims/pdfprinter` | The bottle has no printers. Adds the **Revit PDF** printer; Ghostscript turns its output into PDFs in `~/Documents/Revit-PDF`. |
| `tools/revitini.py` | Writes the `Revit.ini` settings of the `revitini` step (UTF-16, as Revit keeps it). |
| `tools/revitconfig.py` | Adds one setting to `Revit.exe.config` for the `cfgcache` step, keeping the rest of the file as it was, with a copy of the original. |
| `tools/win_shortcut.py` | Reads the Start Menu shortcuts the installer creates and builds the macOS apps from them, with the same command line and icon. |
| `tools/adsk_sfx.py` | Unpacks Autodesk multi-part downloads (Revit 2020, 2021, 2023, the 2024 base release) on the Mac. Their own self-extractor runs out of memory under Wine. |
| `tools/trustpub.py` | Trusts the publishers of the installed add-ins, as **Always Load** would (the `trust` step). |
| `tools/adix.py`, `tools/odis.py` | Read Autodesk's installer manifests and unpack ADIX packages (files and registry) into the bottle, instead of the ODIS installer. |

Each shim builds with `scripts/build-shims.sh <name>` into `build/<name>/`.

## Between the assistant and Revit

`./revit mcp` does not hand the assistant to the server directly. `tools/mcp_gate.py` sits between them on the Mac, for all
three servers: it checks the token, passes on only the tools of the token's tier and writes the log. It reads the MCP
messages line by line and starts the server through `scripts/mcp-launch.sh`, which keeps the project lock and ends its own
processes. See [docs/mcp.md](mcp.md#tokens-and-tiers).

## Advanced: one step at a time

For normal use, `./revit rebuild <year>` runs everything again from scratch. To rerun single steps in an existing
bottle:

```bash
scripts/run-steps.sh <year> <bottle> <step…>   # install and add-in steps
```

Each run writes its logs to `logs/<bottle>/<time>-steps/`: one log per step and `summary.txt`.

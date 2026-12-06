# installers/

Put the files that `./revit install` needs here. Create the folders you need, named as in the tables below (for
example `installers/revit2025/`): in Finder, File → New Folder.

Revit comes only from your own Autodesk Account (manage.autodesk.com → Products and Services → Revit; older versions
under **Previous versions**). Choose the English, Windows 64-bit version: other languages are not tested. If your
account shows no download for Revit, ask your company's Autodesk admin. This project does not provide or link to any
Autodesk files.

## Revit installer

| Revit | What to download | Put it in |
|---|---|---|
| 2020 | All 7 parts `Revit_2020_G1_Win_64bit_r3_dlm_00N_007.sfx.exe` (about 12.2 GB) | `installers/revit2020/` |
| 2023 | All 5 parts `Revit_2023_G1_Win_64bit_dlm_00N_005.sfx.exe` (about 8.3 GB) | `installers/revit2023/` |
| 2024–2027 | `Create_Installer_RVT_<year>_…_WIN64.exe` (32 MB) | `installers/revit<year>/` |

For 2024 and newer the small Create Installer file is enough. `./revit install` reads from it where Autodesk keeps
Revit, downloads the base release (10–11 GB) and the update the file names (1.5–3.7 GB, checksum-checked), and
installs Revit already updated. An interrupted download resumes on the next run. If you already have the base files from an
older download (the parts, or the two `RVT_<year>_NA_win_db_…` files), they are used as they are.

Keep the file names as Autodesk gives them. Only the versions you install need to be here.

## Extra files

- **msls31.dll** (Revit 2021, 2023 and 2024, required) → `installers/redist/win7sp1/x64/`. Revit needs it to show
  text. Where to get it: [What you need](../README.md#what-you-need). A new install of Revit 2020 or 2025–2027 uses no Windows files for text.
- **.NET Framework 4.0** (Revit 2020, 2023, 2024), **WebView2 runtime** (Revit 2024 and newer) and the **RichEdit
  files** (Revit 2021, 2023 and 2024): `./revit install` downloads them from Microsoft by itself, once (.NET 4.0 50 MB, WebView2 about 200 MB,
  the Windows 7 SP1 package with RichEdit about 947 MB). WebView2 is always the newest build: delete
  `installers/redist/webview2/` to get a newer one with the next `./revit install`.

## Add-ins (optional)

For `./revit addins`. It downloads RevitLookup (github.com/lookup-foundation/RevitLookup) and pyRevit
(github.com/pyrevitlabs/pyRevit) into these folders itself and checks them. Enscape you bring yourself:
`./revit addins import enscape <file>` copies it to its place.

| Add-in | Revit | File | Put it in |
|---|---|---|---|
| RevitLookup | 2020 | `RevitLookup-2020.0.0.3-SingleUser.msi` | `installers/addins/revitlookup/` |
| RevitLookup | 2023 | `RevitLookup-2023.5.4-SingleUser.msi` | `installers/addins/revitlookup/` |
| RevitLookup | 2024 | `RevitLookup-2024.3.4-SingleUser.msi` | `installers/addins/revitlookup/` |
| RevitLookup | 2025 | `RevitLookup-2025.2.4-SingleUser.msi` | `installers/addins/revitlookup/` |
| RevitLookup | 2026 | `RevitLookup-2026.1.4-SingleUser.msi` | `installers/addins/revitlookup/` |
| RevitLookup | 2027 | `RevitLookup-2027.0.4-SingleUser.msi` | `installers/addins/revitlookup/` |
| pyRevit 4.8.12 | 2020 | `pyRevit_4.8.12.22247_signed.exe` | `installers/addins/pyrevit48/` |
| pyRevit 7.0.0 | 2023–2026 | `pyRevit_7.0.0.26278_signed.exe` | `installers/addins/pyrevit7/` |
| pyRevit 7.1.0 | 2027 | `pyRevit_7.1.0.26319_signed.exe` | `installers/addins/pyrevit7/` |
| Enscape 3.4.4 | 2020 | `Enscape-3.4.4-94564.msi` | `installers/addins/enscape/` |
| Enscape 4.18 LTS | 2027 | `Enscape-4.18.2.1657-lts.exe` | `installers/addins/enscape/` |
| System.ValueTuple 4.5.0, for Enscape | 2020 | `system.valuetuple.4.5.0.nupkg` | `installers/redist/nuget/` |
| MCP server for Revit (Python) | 2020 | `6ca46b3ea96a8f7cce9894cf865d8f19ca2c549d.tar.gz` (downloaded) | `installers/addins/python-mcp/` |
| Revit MCP Server Write-Tools | 2027 | `PublicMcpServer.exe` | `installers/addins/publicmcpserver/` |
| Revit MCP Server Experimental-Tools | 2027 | `PublicMcpServerExperimental.exe` | `installers/addins/publicmcpserver/` |

`./revit addins` installs Enscape only when you name it: `./revit addins <year> --only enscape --accept-eula enscape`
(the Enscape installer accepts the Enscape EULA). Enscape comes from your Chaos account, System.ValueTuple from nuget.org.
The Revit MCP Server comes from your Autodesk Account; `./revit addins import revitmcp <file>` copies it to its place
([how to install and use it](../docs/mcp.md)).

## Disk space

Approximate sizes:

| Revit | Download | Unpacked | Bottle |
|---|---:|---:|---:|
| 2020 | 12 GB | 17 GB | 20–30 GB |
| 2023 | 8.3 GB | 12.5 GB | 12 GB |
| 2024 | 11 GB | 13 GB | 16 GB |
| 2025 | 15 GB | 12 GB | 7 GB |
| 2026 | 13 GB | 11 GB | 7 GB |
| 2027 | 12 GB | 11 GB | not measured |

`./revit install` needs free space for all three columns together. Afterwards you can delete
`installers/extracted/revit<year>` (the unpacked files). `./revit rebuild` then
unpacks them again from the download; `./revit remove` deletes them for you.

To keep the installer anywhere else, for example on another disk, use `./revit link-installer 2025 <folder>`. That
folder is only read: what the install downloads goes to `installers/revit2025-dl/`. The disk must be connected while you
install.

## Checksums

Optional. [CHECKSUMS.txt](CHECKSUMS.txt) lists the files we tested. To compare yours, for example for Revit 2025
(put your year instead of 2025):

```bash
shasum -a 256 installers/revit2025/*
```

A different checksum for a Revit file means a different build from the one we tested. It may still work.

<details>
<summary>Full folder layout</summary>

```
installers/
├── revit2020/
│   ├── Revit_2020_G1_Win_64bit_r3_dlm_001_007.sfx.exe     all 7 parts (6 × 1.97 GB + 429.8 MB)
│   ├── …
│   └── Revit_2020_G1_Win_64bit_r3_dlm_007_007.sfx.exe
├── revit2023/
│   ├── Revit_2023_G1_Win_64bit_dlm_001_005.sfx.exe        all 5 parts (4 × 1.97 GB + 418 MB)
│   ├── …
│   └── Revit_2023_G1_Win_64bit_dlm_005_005.sfx.exe
├── revit2024/
│   ├── Create_Installer_RVT_2024_3_6_English_WIN64.exe    the only file you need
│   ├── Revit_2024_G1_Win_64bit_r2_dlm_001_005.sfx.exe     downloaded: 5 parts
│   ├── …
│   └── update/Revit_2024_3_6.exe                          downloaded
├── revit2025/
│   ├── Create_Installer_RVT_2025_5_English_WIN64.exe      the only file you need
│   ├── RVT_2025_NA_win_db_001_002.exe                     downloaded
│   ├── RVT_2025_NA_win_db_002_002.7z                      downloaded
│   └── update/Revit_2025_5_0.exe                          downloaded
├── revit2026/
│   ├── Create_Installer_RVT_2026_5_English_WIN64.exe      the only file you need
│   ├── RVT_2026_NA_win_db_001_002.exe                     downloaded (or the old two-file download)
│   ├── RVT_2026_NA_win_db_002_002.7z
│   └── update/Revit_2026_5_0.exe                          downloaded
├── revit2027/
│   ├── Create_Installer_RVT_2027_3_English_WIN64.exe      the only file you need
│   ├── RVT_2027_NA_win_db_001_002.exe                     downloaded (or the old two-file download)
│   ├── RVT_2027_NA_win_db_002_002.7z
│   └── update/Revit_2027_3_0.exe                          downloaded
├── redist/
│   ├── win7sp1/x64/msls31.dll                             the years that need it
│   ├── dotNetFx40_Full_x86_x64.exe                        downloaded; 2020, 2023, 2024
│   ├── webview2/MicrosoftEdgeWebView2RuntimeInstallerX64.exe   downloaded; 2024 and newer
│   └── nuget/system.valuetuple.4.5.0.nupkg                Enscape, 2020
├── addins/                                                optional
│   ├── revitlookup/RevitLookup-<year>….msi
│   ├── pyrevit48/pyRevit_4.8.12.22247_signed.exe          2020
│   ├── pyrevit7/pyRevit_7.0.0.26278_signed.exe            2023–2026
│   ├── pyrevit7/pyRevit_7.1.0.26319_signed.exe            2027
│   ├── python-mcp/<commit>.tar.gz                         downloaded; 2020
│   └── enscape/
│       ├── Enscape-3.4.4-94564.msi                        2020
│       └── Enscape-4.18.2.1657-lts.exe                    2027
└── extracted/                                             created by ./revit install; safe to delete afterwards
```

</details>

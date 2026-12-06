# Revit 2026: ODIS installer, .NET 8 (the 2026.5 update adds .NET 10 and ships the runtime; both get installed).
STATUS=mostly
TESTED=2026.5
GAPS="Dynamo, exports not tested; PDF of 3D sheets hangs"
INSTALLER=odis
DOTNET=net8
PRODKEY=829R1
SIGNIN=idmgr
LICENSING_OK="84"
STEPS=(vc fonts dotnet licensing svcshim idmgr rvt pkgs asc revitini register ncryptshim webview2 d3d9dxvk warpshim gdoff
  rvtfix wineriched wv2fix downloads gdrive)
PKGS="RCLC|RCLCRVT|RVTCPSTLCON|HIVE|DWGSHARED|REX Framework|REX Revit|RSA CommonData|RSA COM|RSA RoReinf|CM4|CMILB4|PrismBaseImageLibrary4|PrismLowImageLibrary4|PrismMediumImageLibrary4|UNITSCHEMAS|RCLEENU|ATF|CORE|CLOUD|SHARED|RVTONLY|RET|OpenUSD|GenerativeDesign"
REVITINI=(Language.Select=ENU)
THEME=1
RICHEDIT=()                        # text on Wine's own RichEdit (rvtfix fix 18): no Microsoft files, no msls31.dll
CRITICAL_EXTRA="ncryptshim rvtfix wineriched"   # without them text crashes Revit: a failure stops the install
RVTFIX_ENV=()
DYNAMO=""
ADDIN_STEPS=(revitlookup pyrevit trust wpfsw check)
ADDIN_WPF_SW=1                     # add-in windows need software WPF (step wpfsw)
LOOKUP=revitlookup/RevitLookup-2026.1.4-SingleUser.msi
PYREVIT=pyrevit7/pyRevit_7.0.0.26278_signed.exe
PYREVIT_ATTACH=""
ENSCAPE=""

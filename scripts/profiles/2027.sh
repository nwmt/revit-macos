# Revit 2027: ODIS installer, .NET 10, sign-in in the browser.
STATUS=works
TESTED=2027.3
GAPS="Large models draw slowly the first time"
# Enscape 4.18 LTS with its fixes: scripts/run-steps.sh 2027 <bottle> enscape trust.
INSTALLER=odis
DOTNET=net10
PRODKEY=829S1
SIGNIN=idmgr
LICENSING_OK="84"
STEPS=(vc fonts dotnet licensing svcshim idmgr rvt pkgs asc revitini cfgcache register ncryptshim webview2 d3d9dxvk
  warpshim gdoff rvtfix wineriched wv2fix downloads dynamo retina mackeys theme steel extras gdrive network)
# materials v5, ENU content split into Imperial/Metric, core is CORE+COREADD+COREEXT, sample projects in RCLRVTSMPL;
# no RET, RSA RoReinf, Generative Design; Dynamo 4.2 (ADIX). Geospatial Coordinate Systems: a dependency of DWGSHARED that
# the manifest does not list; without it Revit can neither read nor assign a model's GIS coordinate system
PKGS="RCLC|RCLCRVT|RVTCPSTLCON|HIVE|DWGSHARED|Geospatial Coordinate Systems|REX Framework|REX Revit|RSA CommonData|RSA COM|CM5|CMILB5|PrismBaseImageLibrary5|PrismLowImageLibrary5|PrismMediumImageLibrary5|UNITSCHEMAS|UNITSCHEMASLOCALE|RCLEENUI|RCLEENUM|ATF|CORE|COREADD|COREEXT|CLOUD|SHARED|SHAREDRENDER|RVTONLY|RVTONLY_CLOUD|OpenUSD|Addins Manager|RCLRVTSMPL|DYNAMO_CORE|DYNAMO_DOCS"
# built-in add-ins step extras moves out (folder/manifest under AddIns): energy and structural analysis, Worksharing
# Monitor, FormIt, and the cloud ones (Forma, Assistant, carbon analysis, cloud rendering, Twinmotion)
EXTRAS=(EnergyAnalysis/EnergyAnalysis.addin EnergyModelGuide/Autodesk.EnergyModelGuide.addin
  HCLoadsAnalysis/Autodesk.HCLoadsAnalysis.addin AnalyticalAutomationTools/AnalyticalAutomationTools.addin
  MemberForces/Autodesk.MemberForces.Application.addin
  ResultsManagerExplorer/Autodesk.ResultsBuilder.DBApplication.addin
  ResultsManagerExplorer/Autodesk.ResultsExplorer.Application.addin
  ResultsManagerExplorer/Autodesk.StructuralRibbon.Application.addin
  WorksharingMonitor/Autodesk.WorksharingMonitor.Application.addin FormItConverter/FormItConverterRibbon.addin
  FormaAnalysisUI/Autodesk.FormaAnalysisUI.addin FormaOpenIn/Autodesk.FormaOpenIn.addin
  Assistant/Autodesk.Assistant.Loader.addin LCASUIClient/Autodesk.LCASUIClient.addin
  TotalCarbonAnalysis/Autodesk.TotalCarbonAnalysis.addin RaaSForRevit/Autodesk.Revit.CloudRendering.addin
  TwinmotionForRevit/Autodesk.TwinmotionForRevit.addin)
UI_LANGS="en-US ru-RU"              # the other 12 interface languages (770 MB) are left out (step pkgs)
# Revit Home without My Insights and without creating cloud projects; no cloud parameters service
# (DisableProductFeedback is left alone: Autodesk's 2027 pages disagree on its values)
REVITINI=(Language.Select=ENU Misc.DisableMyInsights=1 Misc.DisableProjectCreationInHome=1
  Misc.EnableParametersService=0)
THEME=1
RICHEDIT=()                        # text on Wine's own RichEdit (rvtfix fix 18): no Microsoft files, no msls31.dll
CRITICAL_EXTRA="ncryptshim rvtfix wineriched"   # without them text crashes Revit: a failure stops the install
RVTFIX_ENV=()
DYNAMO=27.0                        # Dynamo 4.2 keeps its settings under DynamoRevit's version, 27.0
ADDIN_STEPS=(revitlookup pyrevit trust wpfsw check)
ADDIN_WPF_SW=1                     # add-in windows need software WPF (step wpfsw)
LOOKUP=revitlookup/RevitLookup-2027.0.4-SingleUser.msi
PYREVIT=pyrevit7/pyRevit_7.1.0.26319_signed.exe
PYREVIT_ATTACH=""
ENSCAPE=4

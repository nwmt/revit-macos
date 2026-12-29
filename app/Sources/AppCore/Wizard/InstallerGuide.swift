// What to download from the Autodesk Account for each year (the table of installers/README.md; a test compares them).
public struct InstallerGuide: Equatable, Sendable {
    public let year: Int
    public let file: String
    public let parts: Int                  // 1: Autodesk's Create Installer, and the install downloads the rest
    public let size: String                // "" where not measured
    public let worksFully: Bool

    public static let all: [InstallerGuide] = [
        .createInstaller(2027), .createInstaller(2026, worksFully: false), .createInstaller(2025), .createInstaller(2024),
        InstallerGuide(year: 2023, file: "Revit_2023_G1_Win_64bit_dlm_001_005.sfx.exe", parts: 5, size: "8.3 GB", worksFully: true),
        InstallerGuide(year: 2021, file: "Revit_2021_r3_G1_Win_64bit_dlm_001_006.sfx.exe", parts: 6, size: "", worksFully: true),
        InstallerGuide(year: 2020, file: "Revit_2020_G1_Win_64bit_r3_dlm_001_007.sfx.exe", parts: 7, size: "12.2 GB", worksFully: true),
    ]

    public static func of(_ year: Int) -> InstallerGuide? { all.first { $0.year == year } }

    private static func createInstaller(_ y: Int, worksFully: Bool = true) -> InstallerGuide {
        InstallerGuide(year: y, file: "Create_Installer_RVT_\(y)_…_WIN64.exe", parts: 1, size: "32 MB", worksFully: worksFully)
    }
}

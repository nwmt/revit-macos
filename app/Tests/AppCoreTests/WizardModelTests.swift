// Add Revit: which page shows, the installer from a folder or a file, a check that belongs to the inputs it checked,
// install only after that check passed.
import Foundation
import Testing
@testable import AppCore

/// A status --json answer with the wizard's facts.
func wizardStatus(rosetta: Bool = true, found: Bool = true, version: String = "26.3.0", supported: Bool = true,
                  bottles: [String] = [], busy: Bool = false, msls31: Bool = false, needed: String? = nil) -> EngineOutput {
    let b = bottles.map { #"{"name":"\#($0)","year":"2025","revit":true,"running":false,"addins":[]}"# }.joined(separator: ",")
    let json = """
    {"crossover":{"found":\(found),"path":"/x","version":"\(version)","supported":\(supported)},"rosetta":\(rosetta),"msls31":\(msls31),\
    "busy":{"busy":\(busy),"command":"\(busy ? "install.sh 2026 rvt2026-a" : "")","run_id":"","pid":"","pid_start":"","pgid":"","ctx":""},"bottles":[\(b)]\(needed.map { #","msls31_needed":\#($0)"# } ?? "")}
    """
    return EngineOutput(stdout: Data(json.utf8), stderr: "", exitCode: 0)
}
func out(_ s: String, exit: Int32 = 0, err: String = "") -> EngineOutput { EngineOutput(stdout: Data(s.utf8), stderr: err, exitCode: exit) }
let okInstaller = #"{"year": "2025", "kind": "create-installer", "complete": false, "downloadable": true, "missing": ["RVT_2025_B_002_002.7z"], "problem": "", "files": [{"name": "Create_Installer_RVT_2025_5_English_WIN64.exe", "check": "unknown"}]}"#
let checkEnd = #"{"event":"end","exit_code":0,"result":"ok","failed_action":"","failed_steps":[],"log_dir":""}"#
let mismatchEnd = #"{"event":"end","exit_code":1,"result":"source_mismatch","failed_action":"","failed_steps":[],"log_dir":""}"#

@MainActor final class WizardHarness {
    let h = Harness()
    let system = FakeSystem()
    lazy var wizard = WizardModel(app: h.model, system: system)
    let folder = URL(fileURLWithPath: "/tmp/Revit Installer")

    func status(_ o: EngineOutput) async { await h.fake.setStatus([o]); await h.model.refresh() }
    func installerReady(_ path: URL? = nil) async {
        let p = (path ?? folder).path
        await h.fake.set(query: ["find-installer", p, "2025", "--json"], out(okInstaller))
        await h.fake.set(query: ["link-installer", "2025", p], out("Revit 2025 installer: \(p)\n"))
        wizard.year = 2025
        await wizard.chooseInstaller(path ?? folder)
    }
    /// Runs the check and lets it end with these events.
    func check(_ lines: [String]) async {
        await wizard.runCheck()
        await h.fake.emit(lines)
        await h.model.poll()
    }
}

@MainActor @Suite(.serialized) struct WizardModelTests {

    @Test func thePageFollowsWhatIsMissing() async {
        let w = WizardHarness()
        #expect(w.wizard.page == .loading)
        await w.status(wizardStatus(rosetta: false))
        #expect(w.wizard.page == .tools); #expect(w.wizard.state(.rosetta) == .open)
        await w.status(wizardStatus(found: false))
        #expect(w.wizard.page == .tools); #expect(w.wizard.state(.crossover) == .open)
        await w.status(wizardStatus())
        #expect(w.wizard.page == .installer); #expect(w.wizard.notices.isEmpty)
        #expect(w.wizard.state(.check) == .waiting); #expect(w.wizard.state(.install) == .waiting)
        await w.installerReady()
        #expect(w.wizard.page == .install)
        w.wizard.back()
        #expect(w.wizard.page == .installer); #expect(w.wizard.checkDue == nil)
    }

    @Test func aToolThatIsThereWinsOverItsFailedInstall() async {
        let w = WizardHarness()
        w.system.rosettaError = "no"
        await w.status(wizardStatus(rosetta: false))
        await w.wizard.installRosetta()
        #expect(w.wizard.state(.rosetta) == .failed("no"))
        await w.status(wizardStatus())
        #expect(w.wizard.page == .installer)
    }

    @Test func settingUpTheMacEndsThereAndTheNextShowingIsAnInstall() async {
        let w = WizardHarness()
        await w.status(wizardStatus(found: false))
        w.wizard.begin(year: nil, repair: true)
        #expect(w.wizard.page == .tools)
        await w.status(wizardStatus())
        #expect(w.wizard.page == .macReady)
        w.wizard.reset()
        #expect(w.wizard.page == .installer)
    }

    @Test func theYearAskedForIsTheYearShown() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        w.wizard.begin(year: 2025); #expect(w.wizard.year == 2025)
        w.wizard.begin(year: 1999); #expect(w.wizard.year == 2025)
    }

    @Test func anotherYearAskedForMeanwhileUndoesTheChoice() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        w.wizard.begin(year: nil); w.wizard.begin(year: 2025)
        #expect(w.wizard.page == .install)
        w.wizard.begin(year: 2027)
        #expect(w.wizard.page == .installer); #expect(w.wizard.year == 2027)
    }

    @Test func aDiskIsNamedByWhatGoesThere() {
        func s(_ place: String?) -> SpaceShort { SpaceShort(free: 1, need: 2, place: place) }
        #expect(s(nil).holds == nil); #expect(s("the bottles").holds == .revit)
        #expect(s("installers/revit2025-dl and installers/extracted").holds == .installers)
        #expect(s("installers/extracted and the bottles").holds == .both)
    }

    @Test func aFolderMacOSKeepsClosedIsSaidInWords() async throws {
        let w = WizardHarness()
        await w.status(wizardStatus())
        let dir = FileManager.default.temporaryDirectory.appending(path: "closed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0])
        defer { try? FileManager.default.removeItem(at: dir) }
        await w.wizard.chooseInstaller(dir)
        guard case .failed(let e) = w.wizard.state(.installer) else { Issue.record("no refusal"); return }
        #expect(e.contains("macOS did not let"))
    }

    @Test func anUntestedCrossOverIsANoticeAndStopsNothing() async {
        let w = WizardHarness()
        await w.status(wizardStatus(version: "25.1.0", supported: false))
        #expect(w.wizard.page == .installer)
        #expect(w.wizard.notices.map(\.title) == ["CrossOver 25.1.0: this app is tested with CrossOver 26"])
    }

    @Test func onlyTheMacsProblemsAreNotices() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        let checks = [("host.rosetta", "fail"), ("host.lock", "warn"), ("host.macos", "ok"), ("host.space.bottles", "warn")]
            .map { #"{"id":"\#($0.0)","group":"host","status":"\#($0.1)","title":"\#($0.0)","detail":"","fix":""}"# }
        await w.h.fake.set(query: ["doctor", "--json"], out(#"{"checks":[\#(checks.joined(separator: ","))]}"#, exit: 1))
        await w.wizard.loadMac()
        #expect(w.wizard.notices.map(\.id) == ["host.space.bottles"])   // Rosetta has its page, a running task its own words
    }

    @Test func aDroppedFileMeansItsFolderAndItsYear() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        let p = "/tmp/Downloads"
        await w.h.fake.set(query: ["find-installer", p, "2025", "--json"], out(okInstaller))
        await w.h.fake.set(query: ["link-installer", "2025", p], out("ok\n"))
        #expect(w.wizard.year == 2027)
        await w.wizard.chooseInstaller(URL(fileURLWithPath: p + "/Create_Installer_RVT_2025_5_English_WIN64.exe"))
        #expect(w.wizard.installer?.folder.path == p); #expect(w.wizard.installer?.year == 2025)
        #expect(w.wizard.year == 2025)
    }

    @Test func anotherYearsInstallerIsNotTakenSilently() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        w.wizard.year = 2024
        let found = okInstaller.replacingOccurrences(of: #""kind""#, with: #""years": ["2025", "2027"], "kind""#)
        await w.h.fake.set(query: ["find-installer", w.folder.path, "2024", "--json"], out(found))
        await w.wizard.chooseInstaller(w.folder)
        #expect(w.wizard.state(.installer) == .failed("Revit Installer has no Revit 2024 installer. It has one for 2025, 2027: choose that year above, or bring another file."))
        #expect(w.wizard.year == 2024); #expect(w.wizard.page == .installer)
        #expect(!(await w.h.fake.calls).contains { $0.hasPrefix("run link-installer") })
        w.wizard.year = 2025
        #expect(w.wizard.state(.installer) == .open)                      // the words were about 2024
    }

    @Test func theCheckIsDueOncePerInputs() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        #expect(w.wizard.checkDue == nil)
        await w.installerReady()
        let first = w.wizard.checkDue
        #expect(first != nil)
        await w.wizard.runCheck()
        #expect(w.wizard.checkDue == nil)                                  // running
        await w.h.fake.emit([#"{"event":"end","exit_code":1,"result":"failed","failed_action":"","failed_steps":[],"log_dir":""}"#])
        await w.h.model.poll()
        #expect(w.wizard.checkDue == nil)                                  // failed: only "Check again" starts another
        w.wizard.bottleName = "rvt2025-x"
        #expect(w.wizard.checkDue != nil); #expect(w.wizard.checkDue != first)
        w.wizard.bottleName = "my bottle"
        #expect(w.wizard.checkDue == nil)
        w.wizard.bottleName = "rvt2025-x"
        await w.status(wizardStatus(busy: true))
        #expect(w.wizard.checkDue == nil)                                  // after the other task
    }

    func pick(_ w: WizardHarness, _ year: Int) async {
        let p = "/tmp/Revit \(year)"
        let find = okInstaller.replacingOccurrences(of: #""year": "2025""#, with: #""year": "\#(year)""#)
        w.wizard.year = year
        await w.h.fake.set(query: ["find-installer", p, String(year), "--json"], out(find))
        await w.h.fake.set(query: ["link-installer", String(year), p], out("Revit \(year) installer: \(p)\n"))
        await w.wizard.chooseInstaller(URL(fileURLWithPath: p))
    }

    @Test(arguments: [2020, 2021, 2023, 2024, 2025, 2026, 2027]) func everyYearGoesFromTheInstallerToTheCheck(_ year: Int) async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await pick(w, year)
        #expect(w.wizard.page == .install); #expect(w.wizard.state(.check) == .open)
        await w.wizard.runCheck()
        #expect(await w.h.fake.started.last?.contains("check") == true)
        #expect(await w.h.fake.started.last?.contains(String(year)) == true)
    }

    @Test func anOlderEngineAskingForMsls31DoesNotStopTheCheck() async {
        let w = WizardHarness()
        await w.status(wizardStatus(needed: #"{"2020":true,"2021":true}"#))
        await pick(w, 2021)
        #expect(w.wizard.page == .install); #expect(w.wizard.state(.check) == .open)
    }

    @Test func installRosettaCallsTheSystemAndRefreshes() async {
        let w = WizardHarness()
        await w.h.fake.setStatus([wizardStatus(rosetta: false), wizardStatus(rosetta: true)])
        await w.h.model.refresh()
        await w.wizard.installRosetta()
        #expect(w.system.calls == ["rosetta"]); if case .done = w.wizard.state(.rosetta) {} else { Issue.record("not done") }
    }

    @Test func aRefusedPasswordIsAFailedRow() async {
        let w = WizardHarness()
        await w.status(wizardStatus(rosetta: false))
        w.system.rosettaError = "User canceled."
        await w.wizard.installRosetta()
        #expect(w.wizard.state(.rosetta) == .failed("User canceled.")); #expect(w.wizard.page == .tools)
    }

    @Test func installCrossOverWithBrew() async {
        let w = WizardHarness()
        await w.status(wizardStatus(found: false))
        w.system.brewPath = URL(fileURLWithPath: "/opt/homebrew/bin/brew")
        await w.wizard.installCrossOver()
        #expect(w.system.brewArgs == [["install", "--cask", "crossover"]]); #expect(w.system.opened.isEmpty)
    }

    @Test func installCrossOverWithoutBrewOpensTheDownloadPage() async {
        let w = WizardHarness()
        await w.status(wizardStatus(found: false))
        await w.wizard.installCrossOver()
        #expect(w.system.opened == [URL(string: "https://www.codeweavers.com/crossover")!]); #expect(w.system.brewArgs.isEmpty)
        #expect(w.wizard.crossoverNote == "Install CrossOver, then come back here.")
    }

    enum Pick: CaseIterable, Sendable { case noYear, mismatch, missing, noPayload, linkRefused }

    @Test(arguments: Pick.allCases) func chooseInstallerRefuses(_ c: Pick) async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        w.wizard.year = 2025
        let p = w.folder.path
        let find: String
        switch c {
        case .noYear: find = #"{"year": null, "kind": null, "complete": false, "downloadable": false, "missing": [], "problem": "", "files": []}"#
        case .mismatch: find = #"{"year": "2025", "kind": "archive", "complete": true, "downloadable": false, "missing": [], "problem": "", "files": [{"name": "RVT_2025_B_002_002.7z", "check": "mismatch"}]}"#
        case .missing: find = #"{"year": "2025", "kind": "parts", "complete": false, "downloadable": false, "missing": ["a_002_003.sfx.exe", "a_003_003.sfx.exe"], "problem": "", "files": []}"#
        case .noPayload: find = #"{"year": "2025", "kind": "archive", "complete": false, "downloadable": false, "missing": [], "problem": "payload", "files": []}"#
        case .linkRefused: find = okInstaller
        }
        await w.h.fake.set(query: ["find-installer", p, "2025", "--json"], out(find))
        await w.h.fake.set(query: ["link-installer", "2025", p], out("", exit: 1, err: "!! Another task is running: install.sh 2026 rvt2026-a. Wait until it finishes, then try again.\n"))
        await w.wizard.chooseInstaller(w.folder)
        let want: String
        switch c {
        case .noYear: want = "There is no Revit installer in Revit Installer."
        case .mismatch: want = "RVT_2025_B_002_002.7z does not match its checksum. Download it again from your Autodesk Account."
        case .missing: want = "Some files of the Revit 2025 installer are missing: a_002_003.sfx.exe, a_003_003.sfx.exe"
        case .noPayload: want = "The Revit 2025 installer is not complete. Download all of its files from your Autodesk Account."
        case .linkRefused: want = "Another task is running: install.sh 2026 rvt2026-a. Wait until it finishes, then try again."
        }
        #expect(w.wizard.state(.installer) == .failed(want)); #expect(w.wizard.installer == nil)
    }

    @Test func chooseInstallerLinksAndProposesABottle() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        let runs = await w.h.fake.calls.filter { $0.hasPrefix("run ") }
        #expect(runs == ["run find-installer /tmp/Revit Installer 2025 --json", "run link-installer 2025 /tmp/Revit Installer"])
        #expect(w.wizard.state(.installer) == .done("Revit 2025: the rest is downloaded at install")); #expect(w.wizard.bottleName == "rvt2025-a")
        let w2 = WizardHarness()
        await w2.status(wizardStatus(bottles: ["rvt2025-a", "rvt2025-b"]))
        await w2.installerReady()
        #expect(w2.wizard.bottleName == "rvt2025-c")
    }

    @Test func runCheckOkListsWarnings() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        #expect(w.wizard.state(.check) == .open)
        await w.wizard.runCheck()
        #expect(w.wizard.state(.check) == .working)
        #expect(await w.h.fake.started.last == ["check", "2025", "rvt2025-a"])
        await w.h.fake.emit([#"{"event":"message","level":"warn","text":"only 20 GB free — an install needs up to ~55 GB (download, extracted files, bottle)"}"#, checkEnd])
        await w.h.model.poll()
        #expect(w.wizard.state(.check) == .done("Ready"))
        #expect(w.wizard.checkWarnings == ["only 20 GB free — an install needs up to ~55 GB (download, extracted files, bottle)"])
        #expect(w.wizard.shortOfSpace == [SpaceShort(free: 20, need: 55, place: nil)]); #expect(w.wizard.otherWarnings.isEmpty)
        #expect(w.wizard.state(.install) == .open)
    }

    @Test func aFullDiskIsToldFromTheOtherWarnings() {   // the words of install.sh, pinned in tests/revit-cli.sh too
        let one = SpaceShort("only 30 GB free — an install needs up to ~40 GB (extracted files, bottle)")
        #expect(one == SpaceShort(free: 30, need: 40, place: nil)); #expect(one?.missing == 10)
        #expect(SpaceShort("only 5 GB free on the disk of installers/extracted — this install puts up to ~15 GB there (extracted files)")
                == SpaceShort(free: 5, need: 15, place: "installers/extracted"))
        #expect(SpaceShort("this Mac's name is not in /etc/hosts — Revit waits ~5 s on every lookup of it") == nil)
    }

    @Test func runCheckSourceMismatchThenUnpackAgain() async throws {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        await w.check([#"{"event":"message","level":"error","text":"installers/extracted/revit2025 was unpacked from another installer — use it anyway or unpack again"}"#, mismatchEnd])
        #expect(w.wizard.state(.check) == .failed("installers/extracted/revit2025 was unpacked from another installer — use it anyway or unpack again"))
        #expect(w.wizard.offersSourceChoice)
        await w.wizard.choose(.reextract)
        #expect(await w.h.fake.started.last == ["check", "2025", "rvt2025-a", "--reextract"])
        await w.h.fake.emit([checkEnd]); await w.h.model.poll()
        #expect(w.wizard.state(.check) == .done("Ready"))
        try await w.wizard.install()
        #expect(await w.h.fake.started.last == ["install", "2025", "rvt2025-a", "--yes", "--reextract"])
    }

    @Test func aFailedCheckShowsTheEngineErrors() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        await w.check([#"{"event":"message","level":"error","text":"CrossOver not found — install it"}"#,
                       #"{"event":"message","level":"error","text":"bottle rvt2025-a already exists — pick another name"}"#,
                       #"{"event":"end","exit_code":1,"result":"failed","failed_action":"","failed_steps":[],"log_dir":""}"#])
        #expect(w.wizard.state(.check) == .failed("CrossOver not found — install it\nbottle rvt2025-a already exists — pick another name"))
        #expect(!w.wizard.offersSourceChoice)
        #expect(w.h.model.failure == nil); #expect(w.h.notifier.posts.isEmpty)   // the sheet shows it, nobody else
    }

    @Test func aBadBottleNameKeepsCheckWaiting() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        w.wizard.bottleName = "my bottle"
        #expect(w.wizard.state(.check) == .waiting)
        await w.wizard.runCheck()
        #expect(await w.h.fake.started.isEmpty)
    }

    enum Change: CaseIterable, Sendable { case name, otherFolder, failingFolder, source }

    @Test(arguments: Change.allCases) func aReadyCheckIsUndoneByAnyChange(_ c: Change) async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        await w.check([checkEnd])
        #expect(w.wizard.state(.check) == .done("Ready"))
        switch c {
        case .name: w.wizard.bottleName = "rvt2025-x"
        case .otherFolder: await w.installerReady(URL(fileURLWithPath: "/tmp/Other Installer"))
        case .failingFolder:
            await w.h.fake.set(query: ["find-installer", "/tmp/Empty", "2025", "--json"], out(#"{"year": null, "kind": null, "complete": false, "downloadable": false, "missing": [], "problem": "", "files": []}"#))
            await w.wizard.chooseInstaller(URL(fileURLWithPath: "/tmp/Empty"))
        case .source: await w.h.fake.closeGate(); Task { await w.wizard.choose(.reuseExtracted) }; try? await Task.sleep(for: .milliseconds(50))
        }
        if case .done = w.wizard.state(.check) { Issue.record("check still done after \(c)") }
        #expect(w.wizard.state(.install) == .waiting)
        await #expect(throws: (any Error).self) { try await w.wizard.install() }
        if c == .source { await w.h.fake.openGate() }
    }

    @Test func installIsFollowedUntilTheSheetGoes() async throws {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        await w.check([checkEnd])
        try await w.wizard.install()
        let ctx = w.h.model.watched?.ctx
        #expect(w.wizard.installCtx != nil); #expect(w.wizard.installCtx == ctx)
        w.wizard.reset()   // the sheet went (Hide, Done, Esc): the next showing starts clean, the run goes on
        #expect(w.wizard.installCtx == nil); #expect(w.wizard.installer == nil); #expect(w.wizard.bottleName == "")
        #expect(w.wizard.source == nil); #expect(w.wizard.state(.installer) == .open); #expect(w.wizard.state(.check) == .waiting)
        #expect(w.h.model.watched?.ctx == ctx)
    }

    @Test func aToolStillInstallingIsNotStartedAgain() async {
        let w = WizardHarness()
        await w.status(wizardStatus(rosetta: false))
        w.system.holdRosetta = true
        let first = Task { await w.wizard.installRosetta() }
        for _ in 0..<400 { if w.system.rosettaWaiting { break }; try? await Task.sleep(for: .milliseconds(5)) }   // bounded
        w.wizard.reset()                                                   // the sheet went and came back
        #expect(w.wizard.state(.rosetta) == .working)
        await w.wizard.installRosetta()                                    // refused: one is running
        #expect(w.system.rosettaCalls == 1)
        w.system.releaseRosetta(); await first.value
        #expect(w.wizard.state(.rosetta) != .working)
    }

    @Test func aLateAnswerAfterResetChangesNothing() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        let p = w.folder.path
        await w.h.fake.set(query: ["find-installer", p, "2025", "--json"], out(okInstaller))
        await w.h.fake.set(query: ["link-installer", "2025", p], out("ok\n"))
        await w.h.fake.hold(query: ["link-installer", "2025", p])
        w.wizard.year = 2025
        let t = Task { await w.wizard.chooseInstaller(w.folder) }
        for _ in 0..<400 { if await w.h.fake.heldWaiting { break }; try? await Task.sleep(for: .milliseconds(5)) }   // bounded
        #expect(await w.h.fake.heldWaiting)
        w.wizard.reset()
        await w.h.fake.release(); await t.value
        #expect(w.wizard.installer == nil); #expect(w.wizard.bottleName == ""); #expect(w.wizard.state(.installer) == .open)
    }

    @Test func aLateLinkCannotTakeTheLinkBack() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        let a = w.folder.path, b = "/tmp/Other Installer"
        for p in [a, b] {
            await w.h.fake.set(query: ["find-installer", p, "2025", "--json"], out(okInstaller))
            await w.h.fake.set(query: ["link-installer", "2025", p], out("ok\n"))
        }
        await w.h.fake.hold(query: ["link-installer", "2025", a])
        w.wizard.year = 2025
        let first = Task { await w.wizard.chooseInstaller(w.folder) }
        for _ in 0..<400 { if await w.h.fake.heldWaiting { break }; try? await Task.sleep(for: .milliseconds(5)) }   // bounded
        w.wizard.reset()                                                   // Cancel, then the sheet again
        w.wizard.year = 2025
        let second = Task { await w.wizard.chooseInstaller(URL(fileURLWithPath: b)) }
        try? await Task.sleep(for: .milliseconds(50))
        await w.wizard.chooseInstaller(URL(fileURLWithPath: "/tmp/Third"))   // a second choice while B waits: refused
        #expect(!(await w.h.fake.calls).contains { $0.contains("/tmp/Third") })
        #expect(!(await w.h.fake.calls).contains("run link-installer 2025 \(b)"))   // waits for the earlier link
        await w.h.fake.release(); await first.value; await second.value
        let links = await w.h.fake.calls.filter { $0.hasPrefix("run link-installer") }
        #expect(links == ["run link-installer 2025 \(a)", "run link-installer 2025 \(b)"])   // B is the last word
        #expect(w.wizard.installer?.folder.path == b)
    }

    @Test func busyKeepsCheckAndInstallWaiting() async {
        let w = WizardHarness()
        await w.status(wizardStatus())
        await w.installerReady()
        await w.check([checkEnd])
        await w.status(wizardStatus(busy: true))
        #expect(w.wizard.state(.check) == .waiting); #expect(w.wizard.state(.install) == .waiting)
        #expect(w.wizard.busyText == "install.sh 2026 rvt2026-a")
    }
}

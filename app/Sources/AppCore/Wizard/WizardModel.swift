// The Add Revit sheet (first run too): the tools (Rosetta, CrossOver) when one is missing, the installer, the install.
// The check runs on its own once an installer is chosen; it counts only for the inputs it checked (year, folder, bottle
// name, source choice), and install needs a passed check of the current inputs. One showing of the sheet is one session:
// reset() starts the next, and an answer that comes after it changes nothing.
import Foundation
import Observation

public enum WizardRow: CaseIterable, Sendable { case rosetta, crossover, installer, check, install }

public enum RowState: Equatable, Sendable { case done(String), warning(String), open, waiting, working, failed(String) }

public struct InstallerChoice: Equatable, Sendable {
    public let folder: URL
    public let info: InstallerInfo
    public let year: Int
}

/// A disk with less free space than the install may need, from the check's warning (install.sh).
public struct SpaceShort: Hashable, Sendable {
    public let free, need: Int             // GB
    public let place: String?              // what goes to that disk, when the install uses several
    public var missing: Int { need - free }
    public enum Holds: Sendable { case revit, installers, both }
    public var holds: Holds? {
        guard let p = place else { return nil }
        return !p.contains("the bottles") ? .installers : p.contains("installers/") ? .both : .revit
    }

    public init(free: Int, need: Int, place: String?) { self.free = free; self.need = need; self.place = place }

    public init?(_ warning: String) {
        guard let m = warning.firstMatch(of: /^only (\d+) GB free(?: on the disk of (.+?))? — .*up to ~(\d+) GB/),
              let free = Int(m.1), let need = Int(m.3) else { return nil }
        self.init(free: free, need: need, place: m.2.map(String.init))
    }
}

public enum WizardError: Error, Equatable { case notReady }

/// What the sheet asks for now.
public enum WizardPage: Equatable, Sendable { case loading, tools, macReady, installer, install }

/// The inputs a check ran with.
struct CheckKey: Equatable { let year: Int; let folder: String; let bottle: String; let source: SourceChoice? }

@MainActor @Observable public final class WizardModel {
    @ObservationIgnored let app: AppModel
    @ObservationIgnored let system: any SystemActions

    public private(set) var installer: InstallerChoice?
    public var bottleName = "" { didSet { if bottleName != oldValue { forgetCheck() } } }
    public private(set) var source: SourceChoice?
    public private(set) var crossoverNote: String?
    public private(set) var macChecks: [DoctorReport.Check]?   // This Mac: doctor's host group, nil until it answers
    public private(set) var installCtx: URL?                   // the install this showing started: the sheet follows it
    public var year = InstallerGuide.all[0].year {            // the Revit wanted: what the sheet says to download
        didSet { if year != oldValue { errors[.installer] = nil } }
    }
    private var repair = false             // opened to bring back a missing tool: no other Revit is wanted
    private var session = 0
    // link-installer replaces installers/revit<year>: one at a time, across sessions too, so a late one from a sheet
    // that went cannot point the link back at its folder after a newer choice
    @ObservationIgnored private var linking: Task<EngineOutput?, Never>?

    private var working: Set<WizardRow> = []
    private var errors: [WizardRow: String] = [:]
    private var checkKey: CheckKey?        // the inputs of the check started last
    private var checkCtx: URL?             // its run folder
    private var outcome: (state: RowState, warnings: [String], mismatch: Bool)?

    public init(app: AppModel, system: any SystemActions) { self.app = app; self.system = system }

    // MARK: pages

    public var page: WizardPage {
        func ok(_ r: WizardRow) -> Bool { switch state(r) { case .done, .warning: true; default: false } }
        if app.status == nil { return .loading }
        if !ok(.rosetta) || !ok(.crossover) { return .tools }
        if repair { return .macReady }
        return installer == nil ? .installer : .install
    }

    /// What this showing is for, before anything is chosen in it.
    public func begin(year y: Int?, repair r: Bool = false) {
        guard installCtx == nil else { return }
        if let i = installer {   // a file wants another Revit while this one waits for Install
            guard let y, y != i.year, InstallerGuide.all.contains(where: { $0.year == y }) else { return }
            back()
        }
        repair = r
        if let y, InstallerGuide.all.contains(where: { $0.year == y }) { year = y }
    }

    /// Another installer: the choice is undone, a check that runs goes on and counts for nothing.
    public func back() { installer = nil; errors[.installer] = nil; forgetCheck() }

    public func loadMac() async {
        let my = session
        guard let out = await app.query(["doctor", "--json"]), my == session else { return }
        // a failed check is exit 1 with the JSON
        if let r = try? JSONDecoder.engine.decode(DoctorReport.self, from: out.stdout) { macChecks = r.mac }
    }

    /// What is wrong with this Mac but stops nothing here. Rosetta has its page, a running task its own words.
    public var notices: [DoctorReport.Check] {
        var n = DoctorReport(checks: macChecks ?? []).problems.filter { !["host.rosetta", "host.lock"].contains($0.id) }
        if case .warning(let t) = state(.crossover) { n.append(DoctorReport.Check(id: "crossover.version", status: "warn", title: t)) }
        return n
    }

    // MARK: rows

    public func state(_ row: WizardRow) -> RowState {
        if working.contains(row) { return .working }
        let s = app.status
        let here = row == .rosetta && s?.rosetta == true || row == .crossover && s?.crossover.found == true
        if !here, let e = errors[row] { return .failed(e) }   // a tool installed another way after a failed try is there
        switch row {
        case .rosetta:
            return s?.rosetta == true ? .done(String(localized: "Rosetta is installed")) : .open
        case .crossover:
            guard let c = s?.crossover, c.found else { return .open }
            return c.supported ? .done(String(localized: "CrossOver \(c.version)"))
                : .warning(String(localized: "CrossOver \(c.version): this app is tested with CrossOver 26"))
        case .installer:
            guard let i = installer else { return .open }
            return .done(i.info.complete ? String(localized: "Revit \(String(i.year)): all files here")
                         : String(localized: "Revit \(String(i.year)): the rest is downloaded at install"))
        case .check:
            return checkState()
        case .install:
            if case .done = checkState(), !app.isBusy { return .open }
            return .waiting
        }
    }

    public var busyText: String? { app.busyText }
    public var checkWarnings: [String] { currentOutcome()?.warnings ?? [] }
    public var shortOfSpace: [SpaceShort] { checkWarnings.compactMap(SpaceShort.init) }
    public var otherWarnings: [String] { checkWarnings.filter { SpaceShort($0) == nil } }
    /// The check found the unpacked installer is from another one: offer "Use the existing one" / "Unpack again".
    public var offersSourceChoice: Bool { currentOutcome()?.mismatch ?? false }

    var nameOK: Bool { bottleName.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil }

    var currentKey: CheckKey? {
        installer.map { CheckKey(year: $0.year, folder: $0.folder.path, bottle: bottleName, source: source) }
    }

    private func checkState() -> RowState {
        guard installer != nil, nameOK else { return .waiting }
        if let ctx = checkCtx, checkKey == currentKey, let w = app.watched, w.ctx == ctx, w.phase == .running || w.phase == .finishing {
            return .working
        }
        if app.isBusy { return .waiting }
        if let o = currentOutcome() { return o.state }
        return .open
    }

    /// The result of the last check, when it checked the current inputs and has ended.
    private func currentOutcome() -> (state: RowState, warnings: [String], mismatch: Bool)? {
        guard checkKey != nil, checkKey == currentKey else { return nil }
        if let o = outcome { return o }
        guard let ctx = checkCtx, let w = app.watched, w.ctx == ctx else { return nil }
        let errs = w.state.messages.filter { $0.level == "error" }.map(\.text)
        let o: (state: RowState, warnings: [String], mismatch: Bool)
        switch (w.phase, w.state.end?.kind) {
        case (.ended, .ok?):
            o = (.done(String(localized: "Ready")), w.state.messages.filter { $0.level == "warn" }.map(\.text), false)
        case (.ended, .sourceMismatch?):
            o = (.failed(errs.last ?? ""), [], true)
        case (.ended, _):
            let text = errs.isEmpty ? Failure.lastLines(AppModel.text(ctx.appending(path: "console.log")), 3) : errs.joined(separator: "\n")
            o = (.failed(text), [], false)
        case (.interrupted, _):
            o = (.failed(String(localized: "The check was interrupted.")), [], false)
        default:
            return nil
        }
        outcome = o
        return o
    }

    /// The inputs that wait for their first check; nil while one runs, after its answer and while another task runs.
    public var checkDue: String? {
        guard state(.check) == .open, let k = currentKey else { return nil }
        return "\(k.folder)|\(k.bottle)|\(k.year)"
    }

    private func forgetCheck() { checkKey = nil; checkCtx = nil; outcome = nil; errors[.check] = nil }

    // MARK: actions

    public func installRosetta() async {
        await act(.rosetta) { try await self.system.installRosetta() }
        await app.refresh()
    }

    /// Homebrew installs CrossOver from here; without it a person does, from its page.
    public var installsCrossOver: Bool { system.brew() != nil }

    public func installCrossOver() async {
        guard let _ = system.brew() else {
            system.open(URL(string: "https://www.codeweavers.com/crossover")!)
            crossoverNote = String(localized: "Install CrossOver, then come back here.")
            return
        }
        let logs = (app.dataFolder ?? FileManager.default.temporaryDirectory).appending(path: "logs/app")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        let log = logs.appending(path: "brew-\(f.string(from: Date())).log")
        await act(.crossover) { try await self.system.brewInstall(["install", "--cask", "crossover"], log: log) }
        await app.refresh()
    }

    /// The folder of an installer, or one of its files: then its folder, and the year in its name.
    public func chooseInstaller(_ picked: URL) async {
        guard !working.contains(.installer) else { return }   // one choice at a time: its link-installer may still run
        let my = session
        installer = nil; source = nil; errors[.installer] = nil; forgetCheck()   // "use the unpacked one" was about another installer
        let (folder, named) = Self.place(picked)
        let wanted = named ?? year
        working.insert(.installer); defer { if my == session { working.remove(.installer) } }
        let closed = await Task.detached { Self.isClosed(folder) }.value   // off the main thread: macOS may ask the person first
        guard my == session else { return }
        guard !closed else {
            errors[.installer] = String(localized: "macOS did not let the launcher read \(folder.lastPathComponent). Press Choose… and pick that folder, or allow it in System Settings, Privacy & Security, Files and Folders.")
            return
        }
        let found = await app.query(["find-installer", folder.path, String(wanted), "--json"])
        guard my == session else { return }
        guard let out = found else { errors[.installer] = app.engineError ?? ""; return }
        guard out.exitCode == 0, let info = try? JSONDecoder.engine.decode(InstallerInfo.self, from: out.stdout) else {
            errors[.installer] = Self.trimmed(out.stderr); return
        }
        guard let ys = info.year, let year = Int(ys) else { errors[.installer] = String(localized: "There is no Revit installer in \(folder.lastPathComponent)."); return }
        guard year == wanted else {
            let has = (info.years ?? [ys]).joined(separator: ", ")
            errors[.installer] = String(localized: "\(folder.lastPathComponent) has no Revit \(String(wanted)) installer. It has one for \(has): choose that year above, or bring another file.")
            return
        }
        if let bad = info.files.first(where: { $0.check == "mismatch" }) {
            errors[.installer] = String(localized: "\(bad.name) does not match its checksum. Download it again from your Autodesk Account."); return
        }
        guard info.complete || info.downloadable else {
            errors[.installer] = info.missing.isEmpty
                ? String(localized: "The Revit \(ys) installer is not complete. Download all of its files from your Autodesk Account.")
                : String(localized: "Some files of the Revit \(ys) installer are missing: \(info.missing.joined(separator: ", "))")
            return
        }
        if let earlier = linking { _ = await earlier.value }
        guard my == session else { return }
        let app = self.app
        let t = Task { await app.query(["link-installer", String(year), folder.path]) }
        linking = t
        let linked = await t.value
        if linking == t { linking = nil }
        guard my == session else { return }
        guard let link = linked else { errors[.installer] = app.engineError ?? ""; return }
        guard link.exitCode == 0 else { errors[.installer] = Self.trimmed(link.stderr); return }
        installer = InstallerChoice(folder: folder, info: info, year: year)
        self.year = year
        bottleName = proposedName(year)
    }

    nonisolated static func isClosed(_ folder: URL) -> Bool {
        do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path); return false }
        catch { return (error as? CocoaError)?.code == .fileReadNoPermission }
    }

    static func place(_ u: URL) -> (folder: URL, year: Int?) {
        guard ["exe", "7z", "zip", "iso"].contains(u.pathExtension.lowercased()) else { return (u, nil) }
        let m = u.lastPathComponent.firstMatch(of: /(?:Create_Installer_RVT_|Revit_|RVT_)(\d{4})_/)
        return (u.deletingLastPathComponent(), m.flatMap { Int($0.1) })
    }

    /// rvt<year>-a, or the first rvt<year>-<b…z> no bottle has.
    func proposedName(_ year: Int) -> String {
        let taken = Set((app.status?.bottles ?? []).map(\.name))
        return "abcdefghijklmnopqrstuvwxyz".map { "rvt\(year)-\($0)" }.first { !taken.contains($0) } ?? "rvt\(year)-a"
    }

    public func runCheck() async {
        guard let i = installer, nameOK, let key = currentKey, !working.contains(.check) else { return }
        let my = session
        forgetCheck()
        checkKey = key
        working.insert(.check); defer { if my == session { working.remove(.check) } }
        do {
            try await app.start(.check(year: i.year, bottle: bottleName, source: source))
            if my == session, checkKey == key { checkCtx = app.watched?.ctx }
        } catch {
            if my == session, checkKey == key { errors[.check] = app.engineError ?? (app.isBusy ? (app.busyText ?? "") : "\(error)") }
        }
    }

    public func choose(_ s: SourceChoice) async {
        source = s; forgetCheck()
        await runCheck()
    }

    public func install() async throws {
        guard case .open = state(.install), let i = installer else { throw WizardError.notReady }
        let my = session
        try await app.start(.install(year: i.year, bottle: bottleName, source: source))
        if my == session { installCtx = app.watched?.ctx }   // the sheet follows this run
    }

    /// Back to the start, a new session: no installer, name, source choice, check, Mac answer or install to follow.
    /// What runs in the engine goes on.
    public func reset() {
        session += 1
        repair = false
        installer = nil; source = nil; crossoverNote = nil; errors = [:]
        working = working.intersection(Self.tools)   // Rosetta, CrossOver: still installing, shown so, not started twice
        macChecks = nil; installCtx = nil; year = InstallerGuide.all[0].year
        bottleName = ""
        forgetCheck()
    }

    static let tools: Set<WizardRow> = [.rosetta, .crossover]

    private func act(_ row: WizardRow, _ f: () async throws -> Void) async {
        guard !working.contains(row) else { return }   // one at a time, across showings of the sheet too
        let my = session
        errors[row] = nil
        working.insert(row); defer { working.remove(row) }
        do { try await f() } catch { if my == session { errors[row] = (error as? LocalizedError)?.errorDescription ?? "\(error)" } }
    }

    static func trimmed(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.hasPrefix("!! ") ? String(t.dropFirst(3)) : t   // the engine's mark of an error in Terminal
    }
}

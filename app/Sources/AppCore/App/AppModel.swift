// The app's state: the engine's status, the run it watches, the failure to show. It starts runs (each in a new folder
// under <data>/logs/runs/), follows their events, finds its own run again after a restart, and sends Cancel only to a
// run it has proved is the one it started. A run's life comes from its supervisor process, not from the lock: check
// takes none, and a child may keep the lock after the supervisor died (then the run is "finishing").
import Foundation
import Observation

public enum RunPhase: Equatable, Sendable { case running, finishing, ended, interrupted }

public struct WatchedRun: Equatable, Sendable {
    public let ctx: URL
    public var state: RunState
    public var phase: RunPhase
    public let record: RunRecord?          // non-nil: started by this app (now or before a restart)
    /// Ended well: ok, or stopped on purpose. A failure stays a failure when its details are closed.
    public var succeeded: Bool { phase == .ended && (state.end?.kind == .ok || state.end?.kind == .stopped) }
}

public enum CancelOutcome: Equatable, Sendable { case sent, refused(String) }

public enum AppModelError: Error, Equatable { case busy, noDataFolder }

/// cleanup's answer: its report, or the engine's words when it refused (busy) or could not start.
public enum CleanupAnswer: Equatable, Sendable { case report(CleanupReport), refused(String) }

@MainActor @Observable public final class AppModel {
    public private(set) var status: EngineStatus?
    public private(set) var watched: WatchedRun?
    public private(set) var failure: Failure? { didSet { failureSeen = false } }
    private var failureSeen = false
    /// The failure to tell about; nil once its details were closed. The run keeps its own (failure).
    public var newFailure: Failure? { failureSeen ? nil : failure }
    public private(set) var engineError: String?
    public private(set) var statusProblem: String?   // why there is no first status; nil once one came
    /// Bottles whose Open was pressed and whose Revit is not up yet (the launcher returns at once).
    public private(set) var revitStarting: [String: Date] = [:]
    /// What each Revit opened last, by bottle. Read when it can have changed, not in the poll.
    public private(set) var recent: [String: [RecentFile]] = [:]

    @ObservationIgnored let engine: any EngineClient
    @ObservationIgnored let defaults: UserDefaults
    @ObservationIgnored let notifier: any Notifier
    @ObservationIgnored let dataOverride: URL?
    @ObservationIgnored private var reader: NDJSONReader?
    @ObservationIgnored private var supervisor: (pid: Int32, start: String)?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var lastStatus = Date.distantPast
    @ObservationIgnored private var sweeping = false
    /// The sweep started when a Revit quit (tests wait for it).
    @ObservationIgnored public private(set) var sweepTask: Task<Void, Never>?
    static let recordKey = "lastRun"

    public init(engine: any EngineClient, defaults: UserDefaults, notifier: any Notifier, dataOverride: URL? = nil) {
        self.engine = engine; self.defaults = defaults; self.notifier = notifier; self.dataOverride = dataOverride
    }

    var watchedIsActive: Bool { watched.map { $0.phase == .running || $0.phase == .finishing } ?? false }

    /// The folder of the watched run when it is an install of this app's.
    public var watchedInstall: URL? { watched.flatMap { $0.record?.request.installs == true ? $0.ctx : nil } }

    /// What holds the lock, while no run of the app's is being watched.
    public var busyText: String? {
        guard let s = status, s.busy.busy, !watchedIsActive else { return nil }
        return s.busy.command
    }

    public var isBusy: Bool { starting || watchedIsActive || (status?.busy.busy ?? false) }
    /// A force quit is not repeated: Revit may have been opened again since, with new work in it.
    public var retryRequest: RunRequest? {
        guard let r = watched?.record?.request, !r.lostAddress else { return nil }
        if case .stop = r { return nil }
        return r
    }
    /// What Retry runs: the same request, except that an install that got as far as its bottle is a rebuild
    /// (the engine refuses to install into an existing bottle; Rebuild goes through its confirmation).
    public var recoveryRequest: RunRequest? {
        guard let r = retryRequest else { return nil }
        if case let .install(y, b, s) = r, status?.bottles.contains(where: { $0.name == b }) == true {
            return .rebuild(year: y, bottle: b, source: s)
        }
        return r
    }
    public var dataFolder: URL? { dataOverride ?? status?.app.map { URL(fileURLWithPath: $0.data) } }

    public func refresh() async { _ = await refreshed() }

    /// status --json; false when it could not be read (the old status stays).
    func refreshed() async -> Bool {
        lastStatus = Date()
        guard let out = await query(["status", "--json"]), out.exitCode == 0,
              let s = try? EngineStatus.decode(out.stdout) else {
            if status == nil { statusProblem = engineError ?? "" }
            return false
        }
        statusProblem = nil
        let wasRunning = Set((status?.bottles ?? []).filter(\.running).map(\.name))
        if status != s { status = s }   // an unchanged status is no change: the open menu must not rebuild
        expireStarting(now: Date())
        let quit = wasRunning.subtracting(s.bottles.filter(\.running).map(\.name))
        for b in s.bottles where quit.contains(b.name) { await refreshRecent(b) }   // Revit writes the list when it quits
        if !quit.isEmpty, sweepTask == nil {
            sweepTask = Task { [weak self] in _ = await self?.sweep(notify: true); self?.sweepTask = nil }   // a Revit quit
        }
        return true
    }

    // MARK: starting Revit

    public enum OpenOutcome: Equatable, Sendable { case starting, running([Int32]), refused(String) }

    /// Open: ./revit start, the guard ./revit open uses. Marked before the first await: a second press does nothing.
    public func open(year: Int, bottle: String, viewer: Bool = false) async -> OpenOutcome {
        guard revitStarting[bottle] == nil else { return .starting }
        revitStarting[bottle] = Date()
        await refresh()
        if let b = status?.bottles.first(where: { $0.name == bottle }), b.running {
            revitStarting[bottle] = nil
            return .running(b.revitPids)
        }
        guard let out = await query(["start", String(year), bottle] + (viewer ? ["--viewer"] : [])) else {
            revitStarting[bottle] = nil
            return .refused(engineError ?? "")
        }
        guard out.exitCode == 0 else {
            revitStarting[bottle] = nil
            return .refused(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return .starting
    }

    public enum DebugOutcome: Equatable, Sendable { case started, refused(String) }

    /// Start with a log: ./revit debug, which takes up to a minute. Starting… as for Open; the engine has its guards.
    public func debug(year: Int, bottle: String) async -> DebugOutcome {
        guard revitStarting[bottle] == nil else { return .refused(String(localized: "Revit is starting.")) }
        revitStarting[bottle] = Date()
        guard let out = await query(["debug", String(year), bottle]) else {
            revitStarting[bottle] = nil
            return .refused(engineError ?? "")
        }
        guard out.exitCode == 0 else {
            revitStarting[bottle] = nil
            return .refused(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return .started
    }

    // MARK: recent files

    /// recent --json. An answer that cannot be read keeps the list there is.
    public func refreshRecent(_ b: Bottle) async {
        guard let y = b.yearNumber, let out = await query(["recent", String(y), b.name, "--json"]), out.exitCode == 0,
              let a = try? JSONDecoder.engine.decode(RecentAnswer.self, from: out.stdout) else { return }
        if recent[b.name] != a.files { recent[b.name] = a.files }
    }

    /// Every Revit's list: at launch, and when a page that shows one appears.
    public func refreshRecent() async {
        for b in status?.bottles ?? [] { await refreshRecent(b) }
    }

    func expireStarting(now: Date) {
        let up = Set((status?.bottles ?? []).filter(\.running).map(\.name))
        for (b, t) in revitStarting where up.contains(b) || now.timeIntervalSince(t) >= 180 { revitStarting[b] = nil }
    }

    // MARK: programs left running (./revit cleanup)

    /// cleanup --json: all = also the bottles that run without Revit (Close all), dryRun = only list them, targets =
    /// close only these (the list the person approved; each only while it is still the same process).
    public func cleanup(all: Bool, dryRun: Bool, targets: [Leftover]? = nil) async -> CleanupAnswer {
        var a = ["cleanup"]
        if all { a.append("--all") }
        if dryRun { a.append("--dry-run") }
        if let t = targets {
            guard !t.isEmpty else { return .report(CleanupReport(items: [], skipped: [])) }   // none is none: an empty --targets would mean all
            a += ["--targets", t.map(\.target).joined(separator: ",")]
        }
        guard let out = await query(a + ["--json"]) else { return .refused(engineError ?? "") }
        // exit 1 with a report: some program could not be ended (its PID is in left)
        if let r = try? JSONDecoder.engine.decode(CleanupReport.self, from: out.stdout) { return .report(r) }
        return .refused(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// After a Revit quits and when the app quits: ends what Wine, the app or a G: listing left running (never a bottle
    /// that only runs without Revit). Nothing while a task runs. notify: one notification when something was ended.
    @discardableResult public func sweep(notify: Bool) async -> CleanupReport? {
        guard !sweeping, !isBusy else { return nil }
        sweeping = true
        defer { sweeping = false }
        guard case let .report(r) = await cleanup(all: false, dryRun: false) else { return nil }
        if notify, let c = r.closed, !c.isEmpty {
            notifier.post(title: String(localized: "Closed programs left running"),
                          body: r.items.filter { c.contains($0.pid) }.map(\.name).joined(separator: ", "), url: nil, run: nil)
        }
        return r
    }

    public func query(_ args: [String]) async -> EngineOutput? {
        do { return try await engine.run(args) } catch { engineError = "\(error)"; return nil }
    }

    public func dismissFailure() { failureSeen = true }

    // MARK: starting

    public func start(_ r: RunRequest) async throws {
        guard !isBusy else { throw AppModelError.busy }
        starting = true            // before the first await: a second start meanwhile is refused
        defer { starting = false }
        guard let data = dataFolder else { throw AppModelError.noDataFolder }
        let ctx = data.appending(path: "logs/runs").appending(path: Self.runName())
        try FileManager.default.createDirectory(at: ctx, withIntermediateDirectories: true)
        let pid: Int32
        do { pid = try await engine.start(r.arguments, ctx: ctx) } catch { engineError = "\(error)"; throw error }
        engineError = nil
        let st = await engine.processStart(pid: pid) ?? ""
        let rec = RunRecord(ctx: ctx.path, runID: ctx.lastPathComponent, request: r, pid: pid, pidStart: st)
        let saved = RunRecord(ctx: rec.ctx, runID: rec.runID, request: r.persistable, pid: pid, pidStart: st)
        if let d = try? JSONEncoder().encode(saved) { defaults.set(d, forKey: Self.recordKey) }
        failure = nil
        watch(ctx, record: rec, supervisor: (pid, st))
    }

    /// app-<yyyyMMdd-HHmmss>-<4 hex>: a new folder each time (the engine refuses one that already holds events).
    static func runName() -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        return "app-\(f.string(from: Date()))-\(String(format: "%04x", UInt16.random(in: .min ... .max)))"
    }

    func watch(_ ctx: URL, record: RunRecord?, supervisor sup: (Int32, String)?) {
        watched = WatchedRun(ctx: ctx, state: RunState(), phase: .running, record: record)
        reader = NDJSONReader(url: ctx.appending(path: "events.ndjson"))
        supervisor = sup.map { (pid: $0.0, start: $0.1) }
    }

    // MARK: after a restart

    public func launch() async {
        await refresh()
        await refreshRecent()
        await closeOrphanWarm()
        let record = defaults.data(forKey: Self.recordKey).flatMap { try? JSONDecoder().decode(RunRecord.self, from: $0) }
        if let r = record, !r.pidStart.isEmpty, await engine.processStart(pid: r.pid) == r.pidStart {
            watch(URL(fileURLWithPath: r.ctx), record: r, supervisor: (r.pid, r.pidStart))   // events or not yet
            return
        }
        if let b = status?.busy, b.busy {
            let ctx = URL(fileURLWithPath: b.ctx)
            guard !b.ctx.isEmpty, FileManager.default.fileExists(atPath: ctx.appending(path: "events.ndjson").path) else { return }
            let mine = record.flatMap { $0.ctx == b.ctx && $0.runID == b.runId ? $0 : nil }
            watch(ctx, record: mine, supervisor: b.pidNumber.map { ($0, b.pidStart) })
            await poll()
            return
        }
        if let r = record {
            let ctx = URL(fileURLWithPath: r.ctx)
            var peek = NDJSONReader(url: ctx.appending(path: "events.ndjson"))
            let events = (try? peek.readNew()) ?? []
            guard !events.isEmpty else { return }
            // it ended while the app was away: an install shows how, anything else only when it did not go well
            if let end = RunState.replay(events).end {
                let well = end.kind == .ok || end.kind == .stopped
                guard !Self.isCheck(r.request), r.request.installs || !well else { defaults.removeObject(forKey: Self.recordKey); return }
            }
            watch(ctx, record: r, supervisor: (r.pid, r.pidStart))
            await poll()
        }
    }

    /// A folder listing the app asked for before it went away: no one can stop it now. Only that: a launch closes nothing else.
    func closeOrphanWarm() async {
        guard case let .report(r) = await cleanup(all: false, dryRun: true) else { return }
        let lost = r.items.filter { $0.kind == "gdrive" && $0.reason == "parent_gone" }
        if !lost.isEmpty { _ = await cleanup(all: false, dryRun: false, targets: lost) }
    }

    // MARK: following a run

    public func poll() async { await poll(now: Date()) }

    func poll(now: Date) async {
        var refreshedNow = false
        if let w = watched, w.phase == .running || w.phase == .finishing {
            let ctx = w.ctx
            readEvents()
            if watched?.state.end != nil { await finish(); return }
            let sup = supervisor
            var alive = false
            if let s = sup, !s.start.isEmpty, s.pid > 0 { alive = await engine.processStart(pid: s.pid) == s.start }
            guard watched?.ctx == ctx else { return }
            if alive {
                if watched?.phase != .running { watched?.phase = .running }
            } else {
                // the supervisor is gone: a cached status may predate the lock, so read it now
                guard await refreshed() else { return }
                refreshedNow = true
                guard watched?.ctx == ctx else { return }
                readEvents()
                if watched?.state.end != nil { await finish(); return }
                let runID = watched?.record?.runID ?? ctx.lastPathComponent
                if let b = status?.busy, b.busy, b.runId == runID {
                    if watched?.phase != .finishing { watched?.phase = .finishing }
                } else {
                    watched?.phase = .interrupted
                    failure = watched.map(Self.isWizardCheck) == true ? nil : .interrupted(logDir: Self.resultValue(ctx, "log_dir") ?? "")
                    defaults.removeObject(forKey: Self.recordKey)
                    post()
                }
            }
        }
        if !refreshedNow, now.timeIntervalSince(lastStatus) >= (isBusy || !revitStarting.isEmpty ? 3 : 15) { await refresh() }
    }

    private func readEvents() {
        guard var r = reader, var w = watched else { return }
        let events = (try? r.readNew()) ?? []
        reader = r
        guard !events.isEmpty else { return }
        for e in events { w.state.apply(e) }
        watched = w
    }

    private func finish() async {
        guard var w = watched, let end = w.state.end else { return }
        w.phase = .ended
        watched = w
        failure = Self.isWizardCheck(w) ? nil : Failure.from(end: end, messages: w.state.messages, console: Self.text(w.ctx.appending(path: "console.log")), status: status)
        if w.record != nil { defaults.removeObject(forKey: Self.recordKey) }
        post()
        await refresh()
    }

    /// One notification for the end of the watched run.
    private func post() {
        guard let w = watched, !Self.isWizardCheck(w) else { return }
        let year = w.state.year ?? w.record?.request.year
        let bottle = w.state.bottle ?? w.record?.request.bottle ?? ""
        let title = year.map { String(localized: "Revit \(String($0)) · \(bottle)") } ?? String(localized: "Revit task")
        let body: String
        switch (w.phase, w.state.end?.kind) {
        case (.interrupted, _): body = String(localized: "The task was interrupted.")
        case (_, .ok?): body = String(localized: "Done.")
        case (_, .stopped?): body = String(localized: "Stopped.")
        case (_, .partial?): body = String(localized: "Done, but some steps failed.")
        default: body = String(localized: "The task failed.")
        }
        let log = w.state.end?.logDir ?? Self.resultValue(w.ctx, "log_dir") ?? ""
        notifier.post(title: title, body: body, url: log.isEmpty ? nil : URL(fileURLWithPath: log), run: w.ctx)
    }

    /// Read now, not from the last status: a file from Finder starts Revit without the app's Open. false also when unknown.
    public func revitIsClosed(_ bottle: String) async -> Bool {
        guard revitStarting[bottle] == nil, await refreshed() else { return false }
        return status?.bottles.first { $0.name == bottle }.map { !$0.running } ?? false
    }

    // MARK: Cancel

    /// ctx: the run the person was asked about. Another one may have begun since.
    public func cancel(_ ctx: URL) async -> CancelOutcome {
        guard await refreshed() else { return .refused(String(localized: "Could not read the engine's state.")) }
        guard let w = watched, let r = w.record else { return .refused(String(localized: "This task was not started by the app.")) }
        guard w.ctx == ctx, w.state.end == nil, w.phase != .ended, w.phase != .interrupted else { return .refused(String(localized: "The task has already ended.")) }
        guard w.phase == .running else { return .refused(String(localized: "The task is finishing.")) }
        guard r.request.cancellable else { return .refused(String(localized: "This task cannot be stopped.")) }
        if let b = status?.busy, b.busy, !Self.isCheck(r.request) {   // a check holds no lock: another task may hold it
            guard b.runId == r.runID, b.pidNumber == r.pid else { return .refused(String(localized: "Another task holds the lock.")) }
        }
        // the process and session checks and the signal together, after every await
        guard await engine.interrupt(pid: r.pid, pidStart: r.pidStart) else { return .refused(String(localized: "The task has already ended.")) }
        return .sent
    }

    /// Add Revit checks on its own and shows the answer itself: no notification, no failure to look into.
    static func isWizardCheck(_ w: WatchedRun) -> Bool { w.record.map { isCheck($0.request) } ?? false }
    static func isCheck(_ r: RunRequest) -> Bool { if case .check = r { true } else { false } }

    // MARK: files

    static func text(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    /// A key of <ctx>/result (key=value lines the engine writes).
    static func resultValue(_ ctx: URL, _ key: String) -> String? {
        text(ctx.appending(path: "result")).split(separator: "\n").first { $0.hasPrefix(key + "=") }.map { String($0.dropFirst(key.count + 1)) }
    }
}

// What the version page shows, without a screen: its tabs, the line about fixes, the drafts behind Apply, how a save goes.
// The profile decides through status --json: a tab shows only when the year has its steps.
import Foundation

public enum VersionTab: String, CaseIterable, Hashable, Sendable {
    case display, drive, addins, ai, advanced

    public static func of(_ b: Bottle?) -> [VersionTab] {
        let s = b?.settings ?? [:]
        return allCases.filter {
            switch $0 {
            case .display: SettingsDraft.keys.contains { s[$0] != nil }
            case .drive: s["gdrive"] != nil
            default: true
            }
        }
    }
}

/// A restore point's time as the Mac writes dates; the engine's text when it is not a date.
public enum PointTime {
    public static func text(_ iso: String) -> String {
        (try? Date(iso, strategy: .iso8601))?.formatted(date: .abbreviated, time: .shortened) ?? iso
    }
}

public enum StatusWords {
    public static func of(_ status: String?) -> String {
        switch status {
        case "works": String(localized: "Works")
        case "mostly": String(localized: "Mostly works")
        default: String(localized: "Not tested")
        }
    }
}

public enum FixesLine: Equatable, Sendable {
    case unknown, built(String), newer(built: String, now: String)

    public static func of(built: Built?, now: String?) -> FixesLine {
        guard let b = built, !b.shims.isEmpty else { return .unknown }
        if let n = now, let x = number(n), let y = number(b.shims), y.lexicographicallyPrecedes(x) { return .newer(built: b.shims, now: n) }
        return .built(b.shims)
    }

    /// 0.15.0 as numbers; source:… and unknown are no release and are not compared.
    static func number(_ s: String) -> [Int]? {
        let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard p.count == 3, !p.contains(where: { $0 == nil }) else { return nil }
        return p.compactMap { $0 }
    }
}

/// Display & Keys: what the bottle has and what is picked; Apply sends only what changed.
public struct SettingsDraft: Equatable, Sendable {
    public static let keys = ["retina", "keys", "theme", "steel"]
    /// The price of steel=off, as the engine and versions/<year>.md state it.
    public static func steelCost(year: Int) -> String {
        if year == 2021 {
            return String(localized: "On: printing a model with steel connections can hang or stop with an error. Off: it prints, but the steel connection tools are gone.")
        }
        if year == 2020 {
            return String(localized: "On: Revit closes when it draws a view with steel connections. Off: such views open, but the steel connection tools are gone.")
        }
        return String(localized: "On: models with links wait 1 to 3 minutes on first open. Off: they open faster, but the steel connection tools are gone, and 1 of 7 models tried stopped with a serious error while opening.")
    }

    public let original: [String: String]
    public var picked: [String: String]

    public init(_ settings: [String: String]) {
        original = settings.filter { Self.keys.contains($0.key) }
        picked = original
    }

    /// The same picks over what the bottle has now: a status that comes meanwhile takes nothing back.
    public func rebased(on settings: [String: String]) -> SettingsDraft {
        var d = SettingsDraft(settings)
        for (k, v) in picked where v != original[k] && d.original[k] != nil { d.picked[k] = v }
        return d
    }

    /// retina, keys, steel with a value the buttons cannot show (mixed, "") show no selection.
    public var changes: [String] {
        Self.keys.compactMap { k in
            guard let v = picked[k], v != original[k], Self.options(k).contains(v) else { return nil }
            return "\(k)=\(v)"
        }
    }

    public static func options(_ key: String) -> [String] {
        switch key {
        case "retina": ["on", "compact", "off"]
        case "keys": ["mac", "windows"]
        case "theme": ["mac", "light", "dark"]
        case "steel": ["on", "off"]
        default: []
        }
    }

    public var changesRetina: Bool { changes.contains { $0.hasPrefix("retina=") } }
    public var needsSteelConfirm: Bool { changes.contains("steel=off") }

    public func canApply(running: Bool, busy: Bool) -> Bool { !changes.isEmpty && !running && !busy }
}

/// How the save of a page's settings goes: it runs in the engine like any task, and the tab that sent it
/// (keys) follows it in place.
public enum SavePhase: Equatable, Sendable {
    case idle, saving, failed

    public static func of(watched: WatchedRun?, failure: Failure?, bottle: String, keys: [String]) -> SavePhase {
        guard let w = watched, case .set(_, bottle, let sent)? = w.record?.request,
              sent.contains(where: { s in keys.contains { s.hasPrefix("\($0)=") } }) else { return .idle }
        if w.phase == .running || w.phase == .finishing { return .saving }
        return failure == nil ? .idle : .failed
    }
}

/// Google Drive: the address is typed only when moving to Account, and never kept here once it is saved.
public struct GDriveDraft: Equatable, Sendable {
    public static let keys = ["gdrive", "gdrive_names"]
    public let mode: String
    public let namesKind: String
    public var picked: String
    public var email = ""
    public var russian: Bool

    public init(_ s: GDriveState?) {
        mode = s?.mode ?? "auto"; namesKind = s?.namesKind ?? "en"; picked = mode; russian = namesKind == "ru"
    }

    public func rebased(on s: GDriveState?) -> GDriveDraft {
        var d = GDriveDraft(s)
        if picked != mode { d.picked = picked }
        d.email = email   // Drafts.saved clears it: the engine names no address, so a move to an account may be an earlier one's
        if russian != (namesKind == "ru") { d.russian = russian }
        return d
    }

    public var showsNames: Bool { namesKind != "custom" }
    public var needsEmail: Bool { picked == "account" }
    var emailOK: Bool { email.wholeMatch(of: /[^\s@]+@[^\s@]+\.[^\s@]+/) != nil }

    /// Something typed that is no address yet.
    public var badEmail: Bool { needsEmail && !email.isEmpty && !emailOK }
    public var edited: Bool { !changes.isEmpty || badEmail }

    public var changes: [String] {
        var c: [String] = []
        if picked == "account" {
            if emailOK { c.append("gdrive=\(email)") }
        } else if picked != mode { c.append("gdrive=\(picked)") }
        if showsNames, russian != (namesKind == "ru") { c.append("gdrive_names=\(russian ? "ru" : "en")") }
        return c
    }

    public func canApply(running: Bool, busy: Bool) -> Bool {
        !changes.isEmpty && !badEmail && !running && !busy && (picked != "account" || mode == "account" || emailOK)
    }
}

/// What was changed and not applied yet, per bottle: another tab, the home screen or a closed window does not lose it.
public struct Drafts: Equatable, Sendable {
    public var display: [String: SettingsDraft] = [:]
    public var drive: [String: GDriveDraft] = [:]

    public init() {}

    public func changed(_ t: VersionTab, _ bottle: String) -> Bool {
        switch t {
        case .display: !(display[bottle]?.changes ?? []).isEmpty
        case .drive: drive[bottle]?.edited ?? false
        default: false
        }
    }

    public func unapplied(in bottle: String) -> Bool { VersionTab.allCases.contains { changed($0, bottle) } }

    public mutating func settle(_ bottles: [Bottle]) {
        let now = Dictionary(bottles.map { ($0.name, $0) }) { $1 }
        display = display.filter { now[$0.key] != nil }
        drive = drive.filter { now[$0.key] != nil }
        for (name, b) in now {
            display[name] = display[name]?.rebased(on: b.settings)
            drive[name] = drive[name]?.rebased(on: b.gdrive)
        }
    }

    /// A save that went well, before the next status says so.
    public mutating func saved(_ sent: [String], in bottle: String) {
        if let d = display[bottle] {
            var s = d.original
            for kv in sent.map({ $0.split(separator: "=", maxSplits: 1).map(String.init) }) where kv.count == 2 && s[kv[0]] != nil { s[kv[0]] = kv[1] }
            display[bottle] = d.rebased(on: s)
        }
        if let e = drive[bottle]?.email, sent.contains("gdrive=\(e)") { drive[bottle]?.email = "" }
    }
}

/// Which window a launch opens: the first rule that holds.
public enum LaunchRoute: Equatable, Sendable {
    case activity, addVersion, main, nothing

    public static func noBottles(_ s: EngineStatus?) -> Bool { s?.bottles.isEmpty ?? false }

    /// endedRun: a run ended while the app was away, and no one has seen how.
    public static func pick(activeRun: Bool, endedRun: Bool, forFile: Bool, loginItem: Bool, noBottles: Bool, busy: Bool, showInDock: Bool) -> LaunchRoute {
        if activeRun { return .activity }
        if forFile { return .nothing }
        if endedRun && !loginItem { return .activity }
        if noBottles && !busy && !loginItem { return .addVersion }
        if loginItem || !showInDock { return .nothing }
        return .main
    }
}

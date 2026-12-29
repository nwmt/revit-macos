// The home screen: a row per Revit, the recent files of all of them, what needs attention, and the restore points of
// Revits that are gone. Pure: HomeView draws it.
import Foundation

public enum HomeState: Equatable, Sendable { case ready, blocked, starting, running([Int32]), working, unfinished }   // blocked: no CrossOver or Rosetta

public struct HomeRow: Equatable, Sendable, Identifiable {
    public let year: Int
    public let bottle: String
    public let state: HomeState
    public let caveat: String?              // nil for a year that works
    public let showsBottle: Bool            // the year is on this Mac more than once
    public var ref: BottleRef { BottleRef(year: year, bottle: bottle) }
    /// The Revit in words, told from another of its year.
    public var name: String { showsBottle ? "Revit \(year) (\(bottle))" : "Revit \(year)" }
    public var id: String { bottle }
    public var isRunning: Bool { if case .running = state { true } else { false } }
}

public struct HomeFile: Equatable, Sendable, Identifiable {
    public let file: RecentFile
    public let year: Int
    public let bottle: String
    public let showsBottle: Bool
    public let id: String
}

public enum HomeNotice: Hashable, Sendable {
    case task(title: String, percent: Int?), failed(title: String)
    case noCrossOver, noRosetta
    case trackpad(String), programsLeft(Int)
}

public struct OrphanPoints: Equatable, Sendable {
    public let bottle: String
    public let year: Int
    public let points: [RestorePoint]
}

public struct HomeContent: Equatable, Sendable {
    public let loaded: Bool                 // false until the engine has answered once
    public let rows: [HomeRow]
    public let files: [HomeFile]
    public let notices: [HomeNotice]
    public let orphans: [OrphanPoints]

    public static func make(status: EngineStatus?, watched: WatchedRun?, failure: Failure?, starting: Set<String>,
                            recent: [String: [RecentFile]], trackpad: TrackpadLine, programsLeft: Int) -> HomeContent {
        let rows = rows(status: status, watched: watched, starting: starting)
        return HomeContent(loaded: status != nil, rows: rows, files: files(rows, recent),
                           notices: notices(status: status, watched: watched, failure: failure, trackpad: trackpad, programsLeft: programsLeft),
                           orphans: orphans(status))
    }

    /// Every word of the query is in the file's name, its folder or the year of its Revit.
    public func files(matching query: String) -> [HomeFile] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return files.filter { f in
            let text = "\(f.file.name) \(f.file.where) \(f.year)"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
    }

    /// The file on its way to Revit, when none of the shown rows says so itself.
    public func openingName(_ url: URL?, among shown: [HomeFile]) -> String? {
        guard let url, !shown.contains(where: { $0.file.path == url.path }) else { return nil }
        return url.lastPathComponent
    }

    public static func rows(status: EngineStatus?, watched w: WatchedRun?, starting: Set<String>) -> [HomeRow] {
        let bottles = status?.bottles ?? []
        let active = w.map { $0.phase == .running || $0.phase == .finishing } ?? false
        let blocked = status.map { !$0.crossover.found || !$0.rosetta } ?? false
        let busy = active ? w?.state.bottle ?? w?.record?.request.bottle : nil
        return bottles.compactMap { b -> HomeRow? in
            guard let y = b.yearNumber else { return nil }
            let state: HomeState = b.running ? .running(b.revitPids) : b.name == busy ? .working : !b.ready ? .unfinished
                : starting.contains(b.name) ? .starting : blocked ? .blocked : .ready
            return HomeRow(year: y, bottle: b.name, state: state,
                           caveat: b.support.flatMap { $0.status == "works" ? nil : StatusWords.of($0.status) },
                           showsBottle: bottles.filter { $0.year == b.year }.count > 1)
        }
        .sorted { ($1.year, $0.bottle) < ($0.year, $1.bottle) }
    }

    /// Revit keeps no dates in its lists, so they are dealt in turn, each newest first, the running Revit's before the others'.
    private static func files(_ rows: [HomeRow], _ recent: [String: [RecentFile]]) -> [HomeFile] {
        let lists = (rows.filter(\.isRunning) + rows.filter { !$0.isRunning }).map { ($0, recent[$0.bottle] ?? []) }
        return (0..<(lists.map(\.1.count).max() ?? 0)).flatMap { i in
            lists.compactMap { r, l in i < l.count ? HomeFile(file: l[i], year: r.year, bottle: r.bottle, showsBottle: r.showsBottle, id: "\(r.bottle)/\(i)") : nil }
        }
    }

    private static func notices(status: EngineStatus?, watched: WatchedRun?, failure: Failure?, trackpad: TrackpadLine, programsLeft: Int) -> [HomeNotice] {
        var n: [HomeNotice] = []
        if let a = MenuContent.activity(status: status, watched: watched, failure: failure) {
            let percent = watched?.state.currentAction == "revit" ? watched?.state.downloadPercent : nil
            n.append(a.isFailure ? .failed(title: a.title) : .task(title: a.title, percent: percent))
        }
        if let s = status, !s.bottles.isEmpty {
            if !s.crossover.found { n.append(.noCrossOver) }
            if !s.rosetta { n.append(.noRosetta) }
        }
        if let t = MenuContent.warning(trackpad) { n.append(.trackpad(t)) }
        if programsLeft > 0 { n.append(.programsLeft(programsLeft)) }
        return n
    }

    private static func orphans(_ status: EngineStatus?) -> [OrphanPoints] {
        let points = status?.restorePoints ?? [], known = Set((status?.bottles ?? []).map(\.name))
        var order: [String] = []
        for p in points where !known.contains(p.bottle) && !order.contains(p.bottle) { order.append(p.bottle) }
        return order.compactMap { n in
            let ps = points.filter { $0.bottle == n }
            return ps.first.flatMap { Int($0.year) }.map { OrphanPoints(bottle: n, year: $0, points: ps) }
        }
    }
}

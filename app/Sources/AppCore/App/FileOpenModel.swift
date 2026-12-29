// A Revit file opened from Finder (spec 2026-10-31-finder-open): the engine decides where it goes (`open <file> --dry-run
// --json`), this model walks the files one at a time and asks only what the engine leaves to the user. It never passes
// a file to a Revit of another year: that decision is not here. A copy for a newer Revit is made on an explicit choice.
import Foundation
import Observation

/// The engine's answer. action: open | pick_bottle | choose | unreadable.
public struct OpenPlan: Decodable, Equatable, Sendable {
    public struct Place: Decodable, Equatable, Sendable { public let name: String }
    public struct Newer: Decodable, Equatable, Sendable { public let year: Int; public let bottle: String }
    public let action: String
    public let format: Int?
    public let worksharing: String
    public let bottles: [Place]
    public let newer: [Newer]
    public let canAdd: Bool
    public let say: String
    public var shared: Bool { !worksharing.isEmpty && worksharing != "Not enabled" }
}

public enum FileChoice: Equatable, Sendable { case cancel, add, copy }

/// The dialogs (AppMain draws them; the tests answer them).
@MainActor public protocol FileOpenAsking {
    func tell(file: String, _ text: String)
    /// nil: cancelled.
    func pickBottle(file: String, year: Int, bottles: [String]) -> String?
    func choose(file: String, format: Int, canAdd: Bool, copyTo: Int?, shared: Bool) -> FileChoice
    func addRevit(year: Int)
}

@MainActor @Observable public final class FileOpenModel {
    @ObservationIgnored private let engine: any EngineClient
    @ObservationIgnored private let ask: any FileOpenAsking
    @ObservationIgnored private var queue: [(url: URL, bottle: String?)] = []
    @ObservationIgnored private var ready = false
    /// The file on its way to Revit.
    public private(set) var opening: URL?

    public init(engine: any EngineClient, ask: any FileOpenAsking) { self.engine = engine; self.ask = ask }

    /// The files Finder gave. They wait for start(): they may arrive before the app has finished launching.
    /// bottle: whose list the file is from; it goes there, also while another Revit of its year runs.
    public func add(_ urls: [URL], from bottle: String? = nil) async {
        for u in urls where u != opening && !queue.contains(where: { $0.url == u }) { queue.append((u, bottle)) }
        await drain()
    }

    /// The app is up: the first files go now.
    public func start() async {
        ready = true
        await drain()
    }

    private func drain() async {
        guard ready, opening == nil else { return }
        defer { opening = nil }
        while !queue.isEmpty {
            let f = queue.removeFirst()
            opening = f.url
            await open(f.url, from: f.bottle)
        }
    }

    private func open(_ url: URL, from bottle: String?) async {
        let file = url.lastPathComponent
        if let bottle, let out = await query(["open", url.path, "--bottle", bottle, "--dry-run", "--json"]), out.exitCode == 0,
           let plan = try? JSONDecoder.engine.decode(OpenPlan.self, from: out.stdout), plan.action == "open", plan.bottles.first?.name == bottle {
            await send(url, ["--bottle", bottle]); return
        }
        guard let out = await query(["open", url.path, "--dry-run", "--json"]) else {
            ask.tell(file: file, String(localized: "The engine could not be started.")); return
        }
        guard out.exitCode == 0, let plan = try? JSONDecoder.engine.decode(OpenPlan.self, from: out.stdout) else {
            ask.tell(file: file, out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)); return
        }
        switch plan.action {
        case "open":
            guard let b = plan.bottles.first else { ask.tell(file: file, plan.say); return }
            await send(url, ["--bottle", b.name])
        case "pick_bottle":
            let names = plan.bottles.map(\.name)
            guard let y = plan.format, let b = ask.pickBottle(file: file, year: y, bottles: names) else { return }
            await send(url, ["--bottle", b])
        case "choose":
            guard let y = plan.format else { return }
            let next = plan.shared ? nil : plan.newer.first
            switch ask.choose(file: file, format: y, canAdd: plan.canAdd, copyTo: next?.year, shared: plan.shared) {
            case .cancel: break
            case .add: ask.addRevit(year: y)
            case .copy: if let next { await send(url, ["--copy-for", String(next.year), "--bottle", next.bottle]) }
            }
        default:
            ask.tell(file: file, plan.say)
        }
    }

    private func send(_ url: URL, _ args: [String]) async {
        guard let out = await query(["open", url.path] + args) else {
            ask.tell(file: url.lastPathComponent, String(localized: "The engine could not be started.")); return
        }
        if out.exitCode != 0 { ask.tell(file: url.lastPathComponent, out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func query(_ args: [String]) async -> EngineOutput? { try? await engine.run(args) }
}

// The install as the Add Revit sheet draws it: one row per engine action, in the order of the run's plan (or as the
// actions came, from a run that sends none). No overall percent and no time left: the engine knows neither.
import Foundation

public struct Phase: Equatable, Sendable {
    public enum State: Equatable, Sendable { case todo, running, done, partial, failed, stopped, skipped }
    public let id: String
    public let title: String
    public let state: State
    public let detail: String
    public let percent: Int?                   // of the download's current file, or of the install's steps
}

public enum InstallPhases {
    /// ended: the run is over, so what was going on was cut short, whatever its last event says.
    public static func make(_ s: RunState, ended: Bool = false) -> [Phase] {
        var ids = s.plan?.actions ?? []
        for a in s.actions where !ids.contains(a.id) { ids.append(a.id) }
        return ids.map { id in
            let item = s.actions.first { $0.id == id }
            let failedSteps = id == "steps" ? s.steps.filter { $0.state == "failed" }.count : 0
            let state: Phase.State = switch item.map({ Self.state($0.state) }) ?? .todo {
            case .running where ended: .stopped
            case .done where failedSteps > 0: .partial
            case let s: s
            }
            var detail = "", percent: Int?
            switch (id, state) {
            case ("revit", .running):
                if let p = s.downloadPercent { percent = p; detail = String(localized: "Current file: \(p)%") }
                detail += (detail.isEmpty ? "" : " · ") + String(localized: "resumes if the connection drops")
            case ("steps", .running), ("steps", .failed):
                let total = s.plan?.steps.count ?? s.steps.count
                let over = s.steps.filter { ["done", "failed", "skipped"].contains($0.state) }.count
                detail = String(localized: "\(over) of \(total)")
                if total > 0 { percent = over * 100 / total }
            case ("steps", .partial): detail = String(localized: "\(failedSteps) of \(s.plan?.steps.count ?? s.steps.count) failed")
            default: break
            }
            if state == .done { detail = String(localized: "Done") }
            return Phase(id: id, title: title(id), state: state, detail: detail, percent: percent)
        }
    }

    /// What the screen of a run is called. command: install, rebuild or update; end: nil while it goes on.
    public static func title(_ command: String, _ year: String, end: RunResult?, interrupted: Bool = false) -> String {
        guard let end = end ?? (interrupted ? .failed : nil) else { return MenuContent.verb(command, year) }
        switch (end, command) {
        case (.ok, _): return String(localized: "Revit \(year) is ready")
        case (.partial, _): return String(localized: "Revit \(year) is installed, with problems")
        case (.stopped, "rebuild"): return String(localized: "The rebuild was stopped")
        case (.stopped, "update"): return String(localized: "The update was stopped")
        case (.stopped, _): return String(localized: "The install was stopped")
        case (_, "rebuild"): return String(localized: "Revit \(year) was not rebuilt")
        case (_, "update"): return String(localized: "Revit \(year) was not updated")
        default: return String(localized: "Revit \(year) was not installed")
        }
    }

    public static func title(_ id: String) -> String {
        switch id {
        case "shims": String(localized: "Prepare")
        case "revit": String(localized: "Download Revit")
        case "redist": String(localized: "Download Microsoft components")
        case "unpack": String(localized: "Unpack")
        case "bottle": String(localized: "Create its Windows environment")
        case "steps": String(localized: "Install Revit")
        case "apps": String(localized: "Add it to Applications")
        default: id
        }
    }

    static func state(_ s: String) -> Phase.State {
        switch s {
        case "running": .running
        case "done": .done
        case "failed": .failed
        case "skipped": .skipped
        default: .todo
        }
    }
}

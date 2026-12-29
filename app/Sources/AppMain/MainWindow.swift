// The main window: the home screen, a page per Revit and Activity, each with a way back. Everything decides through the models in AppCore.
import AppCore
import AppKit
import SwiftUI

struct MainWindow: View {
    let app: AppModel
    let env: AppEnvironment

    var body: some View {
        let router = env.router
        NavigationStack {
            Group {
                switch router.place {
                case .home: HomeView(app: app, env: env)
                case .activity: ActivityView(app: app, env: env)
                case .bottle(let ref): VersionView(app: app, env: env, ref: ref).id(ref)   // a draft belongs to its bottle
                }
            }
            .toolbar {
                if router.place != .home {
                    ToolbarItem(placement: .navigation) {
                        Button { router.place = .home } label: { Label("Back", systemImage: "chevron.left") }
                            .keyboardShortcut("[").help("Back to the start")
                    }
                }
            }
        }
        .frame(minWidth: 880, minHeight: 560)
        .onDisappear { router.place = .home }   // the next opening starts at the start
        // one sheet at a time: however it closes, the router hears it went (dropped) and when it is gone
        .sheet(item: Binding(get: { router.sheet }, set: { if $0 == nil { router.dropped() } }), onDismiss: { router.gone() }) { s in
            switch s {
            case .plan(let r): PlanSheet(app: app, env: env, request: r)
            case .recover(let ref): RecoverSheet(app: app, env: env, ref: ref)
            case .addVersion: if let w = env.wizard { AddVersionSheet(wizard: w, app: app, env: env) }
            case .install(let ctx): InstallProgressView(ctx: ctx, app: app, env: env, reopened: true).frame(width: 640, height: 540)
            case .signIn(let o): SignInSheet(app: app, env: env, request: o)
            case .signInGuide(let r): SignInSheet(app: app, env: env, request: OpenRequest(year: r.year, bottle: r.bottle), guide: true)
            }
        }
    }
}

/// Open and Show Revit: one path for the menu, the home screen, the version page and the end of an install. The first Open
/// of a bottle after its install shows the sign-in hint first (SignInHint); files from Finder do not come this way.
@MainActor enum RevitActions {
    static func open(app: AppModel, env: AppEnvironment, year: Int, bottle: String, viewer: Bool = false) async {
        await app.refresh()   // right after an install the status may not have its run record yet
        let built = app.status?.bottles.first { $0.name == bottle }?.built?.time
        if SignInHint(defaults: .standard).due(bottle: bottle, builtTime: built) {
            env.router.show(.signIn(OpenRequest(year: year, bottle: bottle, viewer: viewer))); return
        }
        await start(app: app, year: year, bottle: bottle, viewer: viewer)
    }

    /// Past the hint.
    static func start(app: AppModel, year: Int, bottle: String, viewer: Bool) async {
        switch await app.open(year: year, bottle: bottle, viewer: viewer) {
        case .starting: break
        case .running(let pids): show(pids)
        case .refused(let why): Confirm.tell(String(localized: "Revit \(String(year)) did not start."), why)
        }
    }

    /// Never the app in ~/Applications: it would start a second Revit.
    static func show(_ pids: [Int32]) {
        // activation is cooperative: this app hands it over, or macOS refuses
        let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
        apps.forEach { NSApp.yieldActivation(to: $0) }
        if !apps.contains(where: { $0.activate(from: .current, options: .activateAllWindows) }) {
            Confirm.tell(String(localized: "Could not bring Revit to the front."), "")
        }
    }
}

struct RevitButton: View {
    let app: AppModel
    let env: AppEnvironment
    let year: Int
    let bottle: String
    let running: Bool
    let pids: [Int32]
    let blocked: Bool

    var body: some View {
        if running {
            Button("Show Revit") { RevitActions.show(pids) }.buttonStyle(.borderedProminent)
        } else if app.revitStarting[bottle] != nil {
            Button("Starting…") {}.buttonStyle(.borderedProminent).disabled(true)
        } else {
            Button("Open") { Task { await RevitActions.open(app: app, env: env, year: year, bottle: bottle) } }
                .buttonStyle(.borderedProminent).disabled(blocked)
        }
    }
}

/// What a Revit is doing, in words.
struct StateLine: View {
    let row: HomeRow

    var body: some View {
        HStack(spacing: 6) {
            if row.isRunning { Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true) }
            Text(words).foregroundStyle(row.state == .unfinished || row.state == .blocked ? .orange : .secondary)
        }
    }

    private var words: String {
        let s = switch row.state {
        case .ready: String(localized: "Ready")
        case .blocked: String(localized: "Cannot start: this Mac is not set up")
        case .starting: String(localized: "Starting…")
        case .running: String(localized: "Running")
        case .working: String(localized: "Busy with a task")
        case .unfinished: String(localized: "Install did not finish")
        }
        guard let c = row.caveat, row.state == .ready else { return s }
        return "\(s) (\(c.lowercased()))"
    }
}

/// Open or Show Revit, and the Viewer where the year has one.
struct OpenButtons: View {
    let app: AppModel
    let env: AppEnvironment
    let row: HomeRow

    var body: some View {
        switch row.state {
        case .running(let pids): Button("Show Revit") { RevitActions.show(pids) }.buttonStyle(.borderedProminent).accessibilityLabel("Show \(row.name)")
        case .starting: Button("Starting…") {}.disabled(true)
        case .working, .blocked: Button("Open") {}.disabled(true)
        case .unfinished: Button("Fix…") { env.router.recover(row.ref) }.accessibilityLabel("Fix \(row.name)")
        case .ready:
            if FileManager.default.fileExists(atPath: AppLinks.viewerApp(year: row.year, bottle: row.bottle, home: FileManager.default.homeDirectoryForCurrentUser).path) {
                Button("Viewer") { open(viewer: true) }.disabled(app.isBusy).help("Open Revit Viewer").accessibilityLabel("Open Viewer of \(row.name)")
            }
            Button("Open") { open(viewer: false) }.buttonStyle(.borderedProminent).accessibilityLabel("Open \(row.name)")
        }
    }

    private func open(viewer: Bool) {
        Task { await RevitActions.open(app: app, env: env, year: row.year, bottle: row.bottle, viewer: viewer) }
    }
}

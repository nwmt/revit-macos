// The home screen: open a Revit or a recent file. What needs attention is on top, what is rarely needed at the bottom.
import AppCore
import SwiftUI

struct HomeView: View {
    let app: AppModel
    let env: AppEnvironment
    @State private var programsLeft = 0
    @State private var targeted = false
    @State private var query = ""
    @State private var checkingMac = false
    private static let types = ["rvt", "rfa", "rte", "rft"]

    var body: some View {
        let c = HomeContent.make(status: app.status, watched: app.watched, failure: app.failure, starting: Set(app.revitStarting.keys),
                                 recent: app.recent, trackpad: env.trackpad?.line ?? .off, programsLeft: programsLeft)
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !c.notices.isEmpty {
                    VStack(spacing: 8) { ForEach(c.notices, id: \.self) { NoticeRow(env: env, notice: $0) } }
                }
                if !c.loaded { ProgressView().frame(maxWidth: .infinity).padding(.top, 80) }
                else if c.rows.isEmpty { empty(taskRuns: app.isBusy) }
                else { revits(c.rows) }
                if !c.rows.isEmpty { recent(c) }
                if !c.orphans.isEmpty { RemovedRevits(app: app, env: env, list: c.orphans) }
            }
            .padding(.horizontal, 32).padding(.vertical, 24)
            .frame(maxWidth: 820).frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer(c.rows) }
        .overlay { if targeted { DropHint() } }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter { Self.types.contains($0.pathExtension.lowercased()) }
            guard !files.isEmpty else { return false }
            Task { await env.files?.add(files) }
            return true
        } isTargeted: { targeted = $0 }
        .searchable(text: $query, placement: .toolbar, prompt: "Search recent files")
        .navigationTitle(env.name)
        .routedSheet(isPresented: $checkingMac, router: env.router) { MacCheckSheet(app: app) }
        .task { await app.refreshRecent() }
        .task {   // only while the home screen shows
            while !Task.isCancelled {
                if case let .report(r) = await app.cleanup(all: false, dryRun: true) { programsLeft = r.items.count }
                try? await Task.sleep(for: .seconds(60))
            }
        }
    }

    private func empty(taskRuns: Bool) -> some View {
        ContentUnavailableView {
            Label("No Revit on this Mac yet", systemImage: "cube")
        } description: {
            Text("You need your own Revit license and the installer from your Autodesk Account.")
        } actions: {
            Button("Add Revit version…") { env.router.addVersion() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(taskRuns)
        }
        .padding(.top, 40)
    }

    private func revits(_ rows: [HomeRow]) -> some View {
        VStack(spacing: 0) {
            ForEach(rows) { r in
                RevitRow(app: app, env: env, row: r)
                Divider().padding(.leading, 20)
            }
            Button { env.router.addVersion() } label: {
                Label("Add Revit version…", systemImage: "plus").frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary).disabled(app.isBusy)
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder private func recent(_ c: HomeContent) -> some View {
        let files = c.files(matching: query)
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent files").font(.title3.weight(.semibold))
            if c.files.isEmpty {
                Text("Files you open in Revit appear here after you quit it. You can also drop a Revit file on this window.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if files.isEmpty {
                Text("No recent file matches “\(query)”.").foregroundStyle(.secondary)
            }
            VStack(spacing: 0) { ForEach(files) { FileRow(env: env, item: $0) } }.padding(.horizontal, -10)
        }
    }

    private func footer(_ rows: [HomeRow]) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack {
                Menu("Something wrong?") {
                    ForEach(rows) { r in
                        Button(r.showsBottle ? "Revit \(String(r.year)) (\(r.bottle))…" : "Revit \(String(r.year))…") { env.router.recover(r.ref) }
                    }
                    if !rows.isEmpty { Divider() }
                    Button("Check this Mac…") { checkingMac = true }
                    Button("Past tasks and logs") { env.router.open(.run) }
                    Button("Copy diagnostic report") { Task { await Report.copy(app: app, year: nil, bottle: nil, logDir: nil) } }
                }
                .fixedSize()
                Spacer()
                Button("Settings…") { env.router.open(.settings) }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(.bar)
    }
}

private struct RevitRow: View {
    let app: AppModel
    let env: AppEnvironment
    let row: HomeRow

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Revit \(String(row.year))").font(.system(size: 24, weight: .semibold)).fontWidth(.expanded)
                    if row.showsBottle { Text(row.bottle).foregroundStyle(.secondary) }
                }
                HStack(spacing: 6) {
                    if row.isRunning { Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true) }
                    Text(words).foregroundStyle(row.state == .unfinished ? .orange : .secondary)
                }
            }
            Spacer()
            main.controlSize(.large)
            Button { env.router.page(row.ref, tab: .display) } label: { Image(systemName: "gearshape") }
                .controlSize(.large).help("Settings of Revit \(String(row.year))")
                .accessibilityLabel("Settings of Revit \(String(row.year))")
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
    }

    private var words: String {
        let s = switch row.state {
        case .ready: String(localized: "Ready")
        case .starting: String(localized: "Starting…")
        case .running: String(localized: "Running")
        case .working: String(localized: "Busy with a task")
        case .unfinished: String(localized: "Install did not finish")
        }
        guard let c = row.caveat, row.state == .ready else { return s }
        return "\(s) (\(c.lowercased()))"
    }

    @ViewBuilder private var main: some View {
        switch row.state {
        case .running(let pids): Button("Show Revit") { RevitActions.show(pids) }.buttonStyle(.borderedProminent)
        case .starting: Button("Starting…") {}.disabled(true)
        case .working: Button("Open") {}.disabled(true)
        case .unfinished: Button("Fix…") { env.router.recover(row.ref) }
        case .ready:
            if FileManager.default.fileExists(atPath: AppLinks.viewerApp(year: row.year, bottle: row.bottle, home: FileManager.default.homeDirectoryForCurrentUser).path) {
                Button("Viewer") { open(viewer: true) }.disabled(app.isBusy).help("Open Revit Viewer")
            }
            Button("Open") { open(viewer: false) }.buttonStyle(.borderedProminent)
        }
    }

    private func open(viewer: Bool) {
        Task { await RevitActions.open(app: app, env: env, year: row.year, bottle: row.bottle, viewer: viewer) }
    }
}

private struct FileRow: View {
    let env: AppEnvironment
    let item: HomeFile
    @State private var hovered = false

    var body: some View {
        Button {
            if let p = item.file.path { Task { await env.files?.add([URL(fileURLWithPath: p)]) } }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: item.file.kind.lowercased() == "rfa" ? "cube" : "doc").foregroundStyle(.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.file.name).lineLimit(1).truncationMode(.middle)
                    if !item.file.where.isEmpty { Text(item.file.where).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                }
                Spacer()
                Text(String(item.year)).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(hovered && item.file.path != nil ? AnyShapeStyle(.quaternary.opacity(0.6)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(item.file.path == nil).onHover { hovered = $0 }
        .help(item.file.path == nil ? "This file is on a drive this Mac cannot reach." : "Open in Revit \(String(item.year))")
    }
}

private struct NoticeRow: View {
    let env: AppEnvironment
    let notice: HomeNotice

    var body: some View {
        HStack(spacing: 12) {
            switch notice {
            case .task(let title, let percent):
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                    if let percent { ProgressView(value: Double(percent), total: 100) } else { ProgressView().progressViewStyle(.linear) }
                }
                Button("Details") { env.router.open(.run) }
            case .failed(let title): warning(title, "Details") { env.router.open(.run) }
            case .noCrossOver: warning(String(localized: "CrossOver is not on this Mac, so Revit cannot start."), "Set up…") { env.router.addVersion() }
            case .noRosetta: warning(String(localized: "Rosetta is not on this Mac, so Revit cannot start."), "Set up…") { env.router.addVersion() }
            case .trackpad(let title): warning(title, "Settings…") { env.router.open(.settings) }
            case .programsLeft(let n): warning(String(localized: "\(n) program(s) still running after Revit quit."), "Review…") { env.router.open(.run) }
            }
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func warning(_ text: String, _ button: LocalizedStringKey, _ act: @escaping () -> Void) -> some View {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
        Text(text).fixedSize(horizontal: false, vertical: true)
        Spacer()
        Button(button, action: act)
    }
}

private struct RemovedRevits: View {
    let app: AppModel
    let env: AppEnvironment
    let list: [OrphanPoints]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Removed, can be brought back").font(.title3.weight(.semibold))
            ForEach(list, id: \.bottle) { o in
                ForEach(o.points, id: \.id) { p in
                    HStack {
                        Text("Revit \(String(o.year))")
                        Text(PointTime.text(p.time)).foregroundStyle(.secondary)
                        Spacer()
                        Button("Roll back…") { env.router.ask(.rollback(year: o.year, bottle: o.bottle, id: p.id)) }
                        if p.id == o.points.last?.id {
                            Button("Delete…", role: .destructive) { env.router.ask(.points(year: o.year, bottle: o.bottle, clear: "all")) }
                        }
                    }
                    .disabled(app.isBusy)
                }
            }
        }
    }
}

private struct DropHint: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16).fill(.regularMaterial)
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.tint, lineWidth: 2) }
            .overlay { Text("Drop to open in the Revit the file was saved with").font(.title3) }
            .padding(16).allowsHitTesting(false)
    }
}

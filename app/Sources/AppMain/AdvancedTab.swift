// The Advanced tab of a Revit's page: checks and reports, restore points, updates, starting over, what this install is.
import AppCore
import SwiftUI

struct AdvancedTab: View {
    let app: AppModel
    let env: AppEnvironment
    let ref: BottleRef
    let bottle: Bottle
    @State private var health: DoctorReport?
    @State private var checking = false
    @State private var healthError: String?
    @State private var logStarted = false
    @State private var logError: String?

    private var points: [RestorePoint] { (app.status?.restorePoints ?? []).filter { $0.bottle == ref.bottle && $0.year == String(ref.year) } }

    var body: some View {
        Form {
            Section("Something wrong?") {
                row("Check Revit", "Checks Revit and this Mac. Changes nothing.") {
                    Button(checking ? "Checking…" : "Check now") { check() }.disabled(checking)
                }
                if let e = healthError { Text(e).foregroundStyle(.red) }
                if let h = health?.forApp {
                    if h.problems.isEmpty { Label("All checks passed", systemImage: "checkmark.circle").foregroundStyle(.green) }
                    else { HealthList(checks: h.problems) }
                }
                row("Get Revit working again", "Steps from the safest to the last resort.") { Button("Show the steps…") { env.router.recover(ref) } }
                row("Record the problem", logStarted ? "Make the problem happen, quit Revit, then make a report." : "Starts Revit with a detailed log for the report.") {
                    Button(app.revitStarting[ref.bottle] != nil ? "Starting…" : "Start with a log") { startLog() }
                        .disabled(bottle.running || !bottle.ready || app.isBusy || app.revitStarting[ref.bottle] != nil)
                }
                if let e = logError { Text(e).foregroundStyle(.red) }
                row("Report the problem", "Removes the personal data it recognizes; read it before you post it. Nothing is sent on its own.") {
                    Button("Show logs") { showLogs() }
                    Button("Make report") { Task { await Report.copy(app: app, year: ref.year, bottle: ref.bottle, logDir: nil) } }
                }
            }
            Section {
                if points.isEmpty { Text("No restore points yet.").foregroundStyle(.secondary) }
                ForEach(points, id: \.id) { p in
                    LabeledContent {
                        Button("Roll back…") { env.router.ask(.rollback(year: ref.year, bottle: ref.bottle, id: p.id)) }.disabled(app.isBusy || bottle.running)
                    } label: {
                        SettingLabel(title: "\(PointTime.text(p.time))", hint: Text("Up to \(ByteCountFormatter().string(fromByteCount: p.bytes))"))
                    }
                }
                if points.count > 1 {
                    Button("Delete all but the newest…") { env.router.ask(.points(year: ref.year, bottle: ref.bottle, clear: "old")) }.disabled(app.isBusy)
                }
            } header: { Text("Restore points") } footer: {
                Text("A copy of this Revit with its settings, add-ins and sign-in, made before a rebuild. It takes little space at first and up to its full size later.")
            }
            Section("Update or start over") {
                row("Update Revit", "Choose a newer installer from your Autodesk Account. A restore point is made first when there is room for it.") {
                    Button("Choose installer…") { chooseInstaller() }.disabled(app.isBusy || bottle.running)
                }
                row("Rebuild", fixes) {
                    Button("Rebuild…") { env.router.ask(.plan(.rebuild(year: ref.year, bottle: ref.bottle, source: nil))) }.disabled(app.isBusy)
                }
                row("Remove", "Deletes this Revit, its apps and its restore points.") {
                    Button("Remove…", role: .destructive) { env.router.ask(.plan(.remove(year: ref.year, bottle: ref.bottle))) }.disabled(app.isBusy)
                }
            }
            Section("About this install") {
                LabeledContent("CrossOver bottle", value: bottle.name)
                if let t = bottle.support?.tested, !t.isEmpty { LabeledContent("Tested with Revit", value: t) }
                if let v = bottle.built?.shims, !v.isEmpty { LabeledContent("Fixes", value: v) }
            }
        }
        .task(id: env.router.healthWanted) {
            if env.router.healthWanted { env.router.healthWanted = false; check() }
        }
    }

    private var fixes: LocalizedStringKey {
        if case .newer(_, let n) = FixesLine.of(built: bottle.built, now: app.status?.shimsNow) {
            return "Newer fixes are available (\(n)). Installs Revit afresh with them; a restore point is made first when there is room for it."
        }
        return "Installs Revit afresh with the newest fixes. A restore point is made first when there is room for it."
    }

    private func row<C: View>(_ title: LocalizedStringKey, _ hint: LocalizedStringKey, @ViewBuilder _ buttons: () -> C) -> some View {
        LabeledContent { HStack { buttons() } } label: { SettingLabel(title: title, hint: Text(hint)) }
    }

    private func chooseInstaller() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.allowsMultipleSelection = false
        p.message = String(localized: "Choose the folder with the Revit \(String(ref.year)) installer.")
        if p.runModal() == .OK, let u = p.url {
            env.router.ask(.plan(.update(year: ref.year, bottle: ref.bottle, from: u.path)))
        }
    }

    private func startLog() {
        logStarted = false; logError = nil
        Task {
            switch await app.debug(year: ref.year, bottle: ref.bottle) {
            case .started: logStarted = true
            case .refused(let why): logError = why
            }
        }
    }

    private func check() {
        checking = true
        Task {
            defer { checking = false }
            guard let out = await app.query(["doctor", String(ref.year), ref.bottle, "--json"]) else { healthError = app.engineError; return }
            health = try? JSONDecoder.engine.decode(DoctorReport.self, from: out.stdout)   // a failed check is exit 1 with JSON
            healthError = health == nil ? out.stderr.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        }
    }

    private func showLogs() {
        guard let data = app.dataFolder else { return }
        let l = AppLinks.logs(data: data, bottle: ref.bottle)
        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: l.path) ? l : AppLinks.logs(data: data, bottle: nil))
    }
}

/// doctor's checks: problems in red or orange with what to do, the rest as they are.
struct HealthList: View {
    let checks: [DoctorReport.Check]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(checks, id: \.id) { c in
                VStack(alignment: .leading, spacing: 1) {
                    Label { Text(c.title) } icon: { Image(systemName: symbol(c.status)).foregroundStyle(color(c.status)) }
                    if !c.detail.isEmpty { Text(c.detail).font(.caption).foregroundStyle(.secondary) }
                    if !c.fix.isEmpty, c.status == "fail" || c.status == "warn" {
                        Text(c.fix).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private func symbol(_ s: String) -> String {
        switch s { case "fail": "xmark.circle"; case "warn": "exclamationmark.triangle"; case "ok": "checkmark.circle"; default: "info.circle" }
    }
    private func color(_ s: String) -> Color {
        switch s { case "fail": .red; case "warn": .orange; case "ok": .green; default: .secondary }
    }
}

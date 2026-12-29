// The Add-ins tab of one bottle: the catalog for its year with checkboxes for what can be added, the file an add-in
// needs from the user, the license to accept, Ghostscript, "Install selected"; the run shows in Activity.
import AppCore
import SwiftUI

struct AddinsView: View {
    let model: AddinsModel
    let app: AppModel
    let env: AppEnvironment
    @State private var license: (id: String, url: String)?
    @State private var importing = false
    @State private var importFor = ""

    private var myRun: Bool {
        guard let r = app.watched?.record?.request, case .addins(let y, let b, _, _) = r else { return false }
        return y == model.year && b == model.bottle
    }

    private var running: Bool { app.watched?.phase == .running || app.watched?.phase == .finishing }

    var body: some View {
        Form {
            Section {
                ForEach(model.rows, id: \.id) { r in row(r) }
                if !model.loaded { ProgressView().controlSize(.small) }
                else if model.rows.isEmpty, model.error == nil { Text("No add-ins for Revit \(String(model.year)).").foregroundStyle(.secondary) }
                if let e = model.error { Text(e.isEmpty ? String(localized: "Could not read the add-ins.") : e).foregroundStyle(.red).textSelection(.enabled) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if myRun && app.watched?.succeeded == false || !model.selected.isEmpty {
                ActionBar {
                    if myRun, app.watched?.succeeded == false { Button(running ? "Show progress" : "Show result") { env.router.open(.run) } }
                    Spacer()
                    if !model.selected.isEmpty {
                        Button("Install selected") {
                            Task {
                                do { try await model.installSelected() } catch { Confirm.tell(String(localized: "Another task is running."), app.busyText ?? "") }
                            }
                        }
                        .disabled(app.isBusy || model.working).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .onChange(of: app.watched?.phase) { if myRun, !running { Task { await model.load() } } }
        .routedSheet(isPresented: Binding(get: { license != nil }, set: { if !$0 { license = nil } }), router: env.router) {
            if let l = license {
                VStack(alignment: .leading, spacing: 12) {
                    Text("This add-in has its own license.").font(.headline)
                    if let n = model.rows.first(where: { $0.id == l.id })?.notice, !n.isEmpty {
                        Text(n).fixedSize(horizontal: false, vertical: true)
                    }
                    if let u = URL(string: l.url) { Link(l.url, destination: u) }
                    Text("Installing it means you accept that license.").foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("Cancel") { license = nil }
                        Button("I accept") { model.accept(l.id); license = nil }.keyboardShortcut(.defaultAction)
                    }
                }
                .padding(20).frame(width: 420)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item]) { r in
            if case .success(let u) = r { let id = importFor; Task { await model.importFile(id, u) } }
        }
    }

    @ViewBuilder private func row(_ r: AddinRow) -> some View {
        HStack(alignment: .firstTextBaseline) {
            switch r.state {
            case .available:
                Toggle(isOn: Binding(get: { model.selected.contains(r.id) }, set: { _ in
                    if let url = model.toggle(r.id) { license = (r.id, url) }
                })) { title(r) }
            case .installed:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green); title(r)
                Spacer(); Text("installed").foregroundStyle(.secondary)
            case .needsFile:
                Image(systemName: "doc.badge.plus").foregroundStyle(.secondary); title(r)
                Spacer(); Button("Choose file…") { importFor = r.id; importing = true }.disabled(model.working)
            case .needsTool(let brew):
                Image(systemName: "wrench.and.screwdriver").foregroundStyle(.secondary); title(r)
                Spacer()
                if brew { Button("Install Ghostscript") { Task { await model.installTool(r.id) } }.disabled(model.working) }
                else { Text("Needs Ghostscript: install Homebrew (brew.sh), then come back.").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func title(_ r: AddinRow) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(r.name)
            Text(r.tested ? r.about : "\(r.about). Not tested on Revit \(String(model.year)).").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// The tabs of a Revit's page that change its settings: Display & Keys and Google Drive. Each keeps a draft; Apply sends
// only what changed.
import AppCore
import SwiftUI

struct DisplayKeysTab: View {
    let app: AppModel
    let env: AppEnvironment
    let ref: BottleRef
    let bottle: Bottle
    private var draft: SettingsDraft {
        get { env.drafts.display[ref.bottle] ?? SettingsDraft(bottle.settings) }
        nonmutating set { env.drafts.display[ref.bottle] = newValue }
    }

    private var phase: SavePhase { SavePhase.of(watched: app.watched, failure: app.newFailure, bottle: ref.bottle, keys: SettingsDraft.keys) }

    var body: some View {
        Form {
            Section {
                setting("retina", "Sharpness", [("on", "Sharp"), ("compact", "Sharp, small"), ("off", "Fast")]) {
                    switch $0 {
                    case "on": "Sharp text and drawings on a Retina screen. Views draw slower."
                    case "compact": "Sharp, with smaller text and more room on screen."
                    case "off": "Fastest views; text is less sharp."
                    default: ""
                    }
                }
                setting("theme", "Theme", [("mac", "Follow Mac"), ("light", "Light"), ("dark", "Dark")]) {
                    switch $0 {
                    case "mac": "Light or dark, as your Mac, also while Revit runs."
                    case "light": "Always light."
                    case "dark": "Always dark."
                    default: ""
                    }
                }
                setting("keys", "Shortcuts", [("mac", "Mac"), ("windows", "Windows")]) {
                    switch $0 {
                    case "mac": "Cmd+Z, Cmd+S and Cmd+C work as on a Mac."
                    case "windows": "Cmd works as Alt."
                    default: ""
                    }
                }
            }
            steel
        }
        .disabled(phase == .saving)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SaveBar(env: env, phase: phase, changed: !draft.changes.isEmpty, canApply: draft.canApply(running: bottle.running, busy: app.isBusy),
                    running: bottle.running,
                    note: draft.changesRetina ? "The first start may open the window at another size: maximize it, quit, start again." : nil,
                    revert: { draft = SettingsDraft(bottle.settings) }, apply: apply)
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding(get: { draft.picked[key] ?? "" }, set: { draft.picked[key] = $0 })
    }

    @ViewBuilder private func setting(_ key: String, _ title: LocalizedStringKey, _ options: [(String, LocalizedStringKey)],
                                      hint: (String) -> LocalizedStringKey) -> some View {
        if draft.original[key] != nil {
            let value = draft.picked[key] ?? ""
            LabeledContent {
                Picker(title, selection: binding(key)) { ForEach(options, id: \.0) { Text($0.1).tag($0.0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
            } label: {
                SettingLabel(title: title, hint: SettingsDraft.options(key).contains(value) ? Text(hint(value)) : Text("Set only in part. Pick one."))
            }
        }
    }

    /// The price stays in view whichever way the switch is: speed against tools, and a model that may not open.
    @ViewBuilder private var steel: some View {
        if let s = draft.original["steel"], s != "none" {
            Section {
                if s == "missing" {
                    LabeledContent {
                        Button("Go to Advanced") { env.router.tab = .advanced }
                    } label: { SettingLabel(title: "Steel Connections", hint: Text("A file is missing. Rebuild brings it back.")) }
                } else {
                    LabeledContent {
                        Picker("Steel Connections", selection: binding("steel")) { Text("On").tag("on"); Text("Off").tag("off") }
                            .pickerStyle(.segmented).labelsHidden().fixedSize()
                    } label: { SettingLabel(title: "Steel Connections", hint: Text(steelHint(s))) }
                }
            }
        }
    }

    private func steelHint(_ now: String) -> String {
        var s = SettingsDraft.steelCost(year: ref.year)
        if now == "mixed" { s += " " + String(localized: "It is set only in part now. On puts it right.") }
        if now == "off" { s += " " + String(localized: "If a model stops opening, turn it back on here.") }
        return s
    }

    private func apply() {
        if draft.needsSteelConfirm,
           !Confirm.ask(String(localized: "Turn off Steel Connections?"),
                        SettingsDraft.steelCost(year: ref.year) + "\n\n" + String(localized: "If a model stops opening, turn it back on here."),
                        button: String(localized: "Turn Off"), destructive: true) { return }
        let c = draft.changes
        Task { await Confirm.start(app: app, env: env, .set(year: ref.year, bottle: ref.bottle, settings: c), stay: true) }
    }
}

struct GoogleDriveTab: View {
    let app: AppModel
    let env: AppEnvironment
    let ref: BottleRef
    let bottle: Bottle
    private var draft: GDriveDraft {
        get { env.drafts.drive[ref.bottle] ?? GDriveDraft(bottle.gdrive) }
        nonmutating set { env.drafts.drive[ref.bottle] = newValue }
    }
    private var editing: Binding<GDriveDraft> { Binding(get: { draft }, set: { draft = $0 }) }

    private var phase: SavePhase { SavePhase.of(watched: app.watched, failure: app.newFailure, bottle: ref.bottle, keys: GDriveDraft.keys) }

    var body: some View {
        Form {
            Section {
                Label { SettingLabel(title: mapping, hint: Text(mapped ? "Links to G:\\Shared drives\\… from Windows colleagues open." : "Links to G:\\Shared drives\\… do not open until it is there.")) } icon: { Image(systemName: "externaldrive") }
                Picker("Google account", selection: editing.picked) {
                    Text("Automatic").tag("auto"); Text("Choose one").tag("account"); Text("No G: drive").tag("off")
                }
                if draft.needsEmail {
                    TextField("Address", text: editing.email, prompt: Text(verbatim: draft.mode == "account" ? String(localized: "Another address") : "name@example.com"))
                        .textContentType(.emailAddress).autocorrectionDisabled()
                    if draft.badEmail { Text(verbatim: String(localized: "Type the whole address, like name@example.com.")).font(.callout).foregroundStyle(.secondary) }
                }
                if draft.showsNames { Toggle("Russian Windows folder names too", isOn: editing.russian) }
                else { Text("Own folder names are set.").foregroundStyle(.secondary) }
                if !draft.changes.isEmpty || phase == .failed {
                    LabeledContent {
                        Button("Stop them…") { stop() }.disabled(app.isBusy || bottle.running || app.revitStarting[ref.bottle] != nil)
                    } label: {
                        SettingLabel(title: "Background programs", hint: Text(bottle.running ? "Quit Revit first." : "They run on for a while after you quit Revit, and the drive cannot change until they stop."))
                    }
                }
            }
            if bottle.gdrive?.mapping == "ok", let w = env.warm { PrepareFolder(warm: w, ref: ref) }
        }
        .disabled(phase == .saving)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SaveBar(env: env, phase: phase, changed: draft.edited, canApply: draft.canApply(running: bottle.running, busy: app.isBusy),
                    running: bottle.running, revert: { draft = GDriveDraft(bottle.gdrive) }, apply: apply)
        }
    }

    private var mapped: Bool { bottle.gdrive.map { $0.mode != "off" && $0.mapping == "ok" } ?? false }

    private var mapping: LocalizedStringKey {
        guard let g = bottle.gdrive, g.mode != "off" else { return "Revit has no G: drive" }
        switch g.mapping {
        case "ok": return "G: is your Google Drive"
        case "account-missing": return "The Google Drive account of G: is not on this Mac"
        case "stale": return "G: needs setting up again"
        default: return g.accounts == "zero" ? "Google Drive is not on this Mac" : "G: is not set up yet"
        }
    }

    private func apply() {
        let c = draft.changes
        Task { await Confirm.start(app: app, env: env, .set(year: ref.year, bottle: ref.bottle, settings: c), stay: true) }
    }

    private func stop() {
        guard Confirm.ask(String(localized: "Stop the background programs of Revit \(String(ref.year))?"),
                          String(localized: "Revit itself is closed. The programs start again with it."),
                          button: String(localized: "Stop"), destructive: false) else { return }
        Task {
            guard env.files?.opening == nil, await app.revitIsClosed(ref.bottle) else {
                Confirm.tell(String(localized: "Revit \(String(ref.year)) is open or starting."), String(localized: "Quit Revit first, then change Google Drive.")); return
            }
            await Confirm.start(app: app, env: env, .stop(year: ref.year, bottle: ref.bottle))
        }
    }
}

/// Lists a folder of G: ahead, because a person named it: Revit's Open dialog then does not wait on each subfolder.
private struct PrepareFolder: View {
    let warm: WarmModel
    let ref: BottleRef
    @State private var folder = ""
    @State private var levels = 1

    var body: some View {
        Section {
            HStack {
                TextField("Folder", text: $folder, prompt: Text(verbatim: "G:\\Shared drives\\Team\\Projects")).autocorrectionDisabled()
                Button("Choose…") { choose() }
            }
            Picker("Subfolders", selection: $levels) { Text("1 level").tag(1); Text("2 levels").tag(2); Text("3 levels").tag(3) }
            HStack {
                if warm.bottle == ref.bottle { ProgressView().controlSize(.small); Text(warm.line.isEmpty ? String(localized: "Listing…") : warm.line) }
                else if warm.running { Text("Preparing a folder for another Revit.").foregroundStyle(.secondary) }
                else if !warm.line.isEmpty { Text(warm.line).foregroundStyle(warm.failed ? .red : .secondary).textSelection(.enabled) }
                Spacer()
                if warm.bottle == ref.bottle {
                    Button("Cancel") { warm.cancel() }
                } else {
                    Button("Prepare folder") { warm.start(year: ref.year, bottle: ref.bottle, folder: folder.trimmingCharacters(in: .whitespaces), depth: levels) }
                        .disabled(folder.trimmingCharacters(in: .whitespaces).isEmpty || warm.running)
                }
            }
        } header: {
            Text("Is Revit's Open dialog slow on G:?")
        } footer: {
            Text("Google Drive fetches each new folder from the internet. Prepare a folder once, and its subfolders are listed ahead. It can run while Revit is open.")
        }
    }

    private func choose() {
        let p = NSOpenPanel()
        p.canChooseFiles = false; p.canChooseDirectories = true; p.allowsMultipleSelection = false
        if p.runModal() == .OK, let u = p.url { folder = u.path }
    }
}

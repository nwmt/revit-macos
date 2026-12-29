// The settings of one Revit: its name and state, then the tabs its year's profile has. What is rarely needed is in Advanced.
import AppCore
import SwiftUI

struct VersionView: View {
    let app: AppModel
    let env: AppEnvironment
    let ref: BottleRef

    var body: some View {
        let rows = HomeContent.rows(status: app.status, watched: app.watched, starting: Set(app.revitStarting.keys))
        if let b = app.status?.bottles.first(where: { $0.name == ref.bottle }), let row = rows.first(where: { $0.bottle == ref.bottle }) {
            let tabs = VersionTab.of(b)
            let tab = tabs.contains(env.router.tab) ? env.router.tab : tabs[0]
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 20) {
                    header(b, row)
                    Picker("Settings", selection: Binding(get: { tab }, set: { env.router.tab = $0 })) {
                        ForEach(tabs, id: \.self) { Text(env.drafts.changed($0, ref.bottle) ? "\(title($0)) •" : title($0)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                .frame(maxWidth: 704, alignment: .leading).padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 4)   // the width of a grouped form
                Group {
                    switch tab {
                    case .display: DisplayKeysTab(app: app, env: env, ref: ref, bottle: b)
                    case .drive: GoogleDriveTab(app: app, env: env, ref: ref, bottle: b)
                    case .addins: AddinsTab(app: app, env: env, ref: ref)
                    case .ai: AiTab(app: app, env: env, ref: ref, bottle: b)
                    case .advanced: AdvancedTab(app: app, env: env, ref: ref, bottle: b)
                    }
                }
                .formStyle(.grouped).scrollContentBackground(.hidden)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Revit \(String(ref.year))")
        } else {
            ContentUnavailableView("This Revit is gone.", systemImage: "questionmark.folder")
        }
    }

    private func header(_ b: Bottle, _ row: HomeRow) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Revit \(String(ref.year))").font(.system(size: 24, weight: .semibold)).fontWidth(.expanded)
                    if row.showsBottle { Text(row.bottle).foregroundStyle(.secondary) }
                }
                StateLine(row: row)
                HStack(spacing: 6) {
                    if let g = b.support?.gaps, !g.isEmpty { Text("Known limits: \(g).").foregroundStyle(.secondary) }
                    if !env.repo.isEmpty, let u = URL(string: "https://github.com/\(env.repo)/blob/main/versions/\(ref.year).md") {
                        Link("What works", destination: u)
                    }
                }
                .font(.callout)
            }
            Spacer()
            OpenButtons(app: app, env: env, row: row).controlSize(.large)
        }
    }

    private func title(_ t: VersionTab) -> String {
        switch t {
        case .display: String(localized: "Display & Keys")
        case .drive: String(localized: "Google Drive")
        case .addins: String(localized: "Add-ins")
        case .ai: String(localized: "AI Assistant")
        case .advanced: String(localized: "Advanced")
        }
    }
}

/// The bar under a page's form: there only when there is something to do.
struct ActionBar<C: View>: View {
    @ViewBuilder let content: C

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) { content }.padding(.horizontal, 20).padding(.vertical, 12)
        }
        .background(.bar)
    }
}

/// Changed settings: saved on this page, not in Activity; a failure has its details there.
struct SaveBar: View {
    let env: AppEnvironment
    let phase: SavePhase
    let changed: Bool
    let canApply: Bool
    let running: Bool
    var note: LocalizedStringKey?
    let revert: () -> Void
    let apply: () -> Void

    var body: some View {
        if changed || phase != .idle {
            ActionBar {
                if phase == .saving {
                    ProgressView().controlSize(.small)
                    Text("Saving…")
                    Spacer()
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        if phase == .failed {
                            HStack {
                                Text("Could not save.").foregroundStyle(.red)
                                Button("Details") { env.router.open(.run) }.buttonStyle(.link)
                            }
                        }
                        if running { Text("Quit Revit first, then apply.") } else if phase != .failed { Text("Applies the next time Revit starts.") }
                        if let note { Text(note).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    Spacer()
                    if changed { Button("Revert", action: revert) }
                    Button("Apply", action: apply).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canApply)
                }
            }
        }
    }
}

/// A setting's name with what it does under it.
struct SettingLabel: View {
    let title: LocalizedStringKey
    let hint: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            hint.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct AddinsTab: View {
    let app: AppModel
    let env: AppEnvironment
    let ref: BottleRef
    @State private var model: AddinsModel?

    var body: some View {
        Group {
            if let model { AddinsView(model: model, app: app, env: env) } else { ProgressView() }
        }
        .task(id: ref) {
            let m = AddinsModel(app: app, system: MacSystemActions(), year: ref.year, bottle: ref.bottle)
            model = m
            await m.load()
        }
    }
}

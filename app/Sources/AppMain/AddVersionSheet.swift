// Add Revit, a sheet over the main window (the first run too): the missing tools when there are any, the installer, the
// install. After Install the same sheet follows that install until it goes; closing it leaves the install running in
// Activity. Every state is WizardModel's; a new showing starts clean.
import AppCore
import SwiftUI
import UniformTypeIdentifiers

struct AddVersionSheet: View {
    @Bindable var wizard: WizardModel
    let app: AppModel
    let env: AppEnvironment

    var body: some View {
        Group {
            if let ctx = wizard.installCtx { InstallProgressView(ctx: ctx, app: app, env: env) }
            else {
                switch wizard.page {
                case .loading: loading
                case .tools: ToolsPage(wizard: wizard, app: app, env: env)
                case .macReady: macReady
                case .installer: InstallerPage(wizard: wizard, env: env)
                case .install: InstallPage(wizard: wizard, app: app, env: env)
                }
            }
        }
        .frame(width: 640, height: 540)   // the main window is at least 560 high: the sheet fits with its buttons
        .onChange(of: env.router.wizardStart, initial: true) { _, s in
            if let s { wizard.begin(year: s.year, repair: s.repair); env.router.wizardStart = nil }
        }
        .task { if wizard.macChecks == nil { await wizard.loadMac() } }
        .onDisappear { wizard.reset() }   // however it closes: the next showing starts clean; a run goes on
    }

    private var macReady: some View {
        SheetPage(title: "This Mac is ready", subtitle: "Your Revit can start again.") {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green).accessibilityHidden(true)
                .frame(maxWidth: .infinity).padding(.top, 100)
        } footer: {
            Spacer()
            Button("Done") { env.router.close() }.keyboardShortcut(.defaultAction)
        }
    }

    private var loading: some View {
        SheetPage(title: "Add Revit") {
            if let e = app.statusProblem {
                Text("Could not check this Mac.").font(.headline)
                if !e.isEmpty { Text(e).foregroundStyle(.secondary).textSelection(.enabled) }
                Button("Try again") { Task { await app.refresh() } }
            } else { ProgressView().frame(maxWidth: .infinity).padding(.top, 120) }
        } footer: {
            Spacer()
            Button("Cancel", role: .cancel) { env.router.close() }.keyboardShortcut(.cancelAction)
        }
    }
}

/// A page of the sheet: its title, what it asks for, its buttons.
private struct SheetPage<C: View, F: View>: View {
    let title: LocalizedStringKey
    var subtitle: LocalizedStringKey?
    @ViewBuilder let content: C
    @ViewBuilder let footer: F

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(.system(size: 24, weight: .semibold)).fontWidth(.expanded)
                        if let s = subtitle { Text(s).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    }
                    content
                }
                .padding(.horizontal, 28).padding(.vertical, 24).frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing: 12) { footer }.padding(.horizontal, 28).padding(.vertical, 14)
        }
    }
}

/// What is wrong with this Mac but does not stop the install.
private struct MacNotices: View {
    let wizard: WizardModel

    var body: some View {
        let n = wizard.notices
        if !n.isEmpty {
            HealthList(checks: n).padding(.horizontal, 14).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

// MARK: Rosetta and CrossOver

private struct ToolsPage: View {
    let wizard: WizardModel
    let app: AppModel
    let env: AppEnvironment

    var body: some View {
        SheetPage(title: "Get this Mac ready", subtitle: "Revit is a Windows program. Two things let it run on a Mac.") {
            VStack(spacing: 0) {
                tool(.rosetta, "Rosetta", "From Apple, free. Installing it accepts Apple's license for Rosetta; macOS asks for your password.",
                     button: "Install Rosetta…") { await wizard.installRosetta() }
                Divider().padding(.leading, 48)
                tool(.crossover, "CrossOver", "Runs Windows programs without a virtual machine. It is paid, with a free trial.",
                     button: wizard.installsCrossOver ? "Install CrossOver…" : "Get CrossOver…") { await wizard.installCrossOver() }
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            MacNotices(wizard: wizard)
        } footer: {
            Text("This page goes on by itself when both are here.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", role: .cancel) { env.router.close() }.keyboardShortcut(.cancelAction)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await app.refresh() }   // back from CrossOver's page
        }
    }

    private func tool(_ row: WizardRow, _ name: LocalizedStringKey, _ about: LocalizedStringKey, button: LocalizedStringKey,
                      _ run: @escaping () async -> Void) -> some View {
        let s = wizard.state(row)
        let here = switch s { case .done, .warning: true; default: false }
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: here ? "checkmark.circle.fill" : "circle").foregroundStyle(here ? .green : .secondary).font(.title3).frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(about).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if case .failed(let e) = s { Text(e).font(.callout).foregroundStyle(.red).textSelection(.enabled) }
                if row == .crossover, !here, let n = wizard.crossoverNote { Text(n).font(.callout) }
            }
            Spacer(minLength: 16)
            if s == .working { ProgressView().controlSize(.small) }
            else if here { Text("Installed").foregroundStyle(.secondary) }
            else { Button(button) { Task { await run() } } }
        }
        .padding(16)
    }
}

// MARK: the installer

private struct InstallerPage: View {
    @Bindable var wizard: WizardModel
    let env: AppEnvironment
    @State private var picking = false
    @State private var targeted = false
    private static let account = URL(string: "https://manage.autodesk.com")!

    var body: some View {
        let g = InstallerGuide.of(wizard.year) ?? InstallerGuide.all[0]
        let working = wizard.state(.installer) == .working
        SheetPage(title: "Which Revit?") {
            VStack(alignment: .leading, spacing: 8) {
                Picker("Revit version", selection: $wizard.year) {
                    ForEach(InstallerGuide.all, id: \.year) { Text(String($0.year)).tag($0.year) }
                }
                .pickerStyle(.segmented).labelsHidden().disabled(working)
                HStack(spacing: 6) {
                    Text(g.worksFully ? "Everyday work runs well." : "Mostly works: some features are broken or not tested.").foregroundStyle(.secondary)
                    if !env.repo.isEmpty, let u = URL(string: "https://github.com/\(env.repo)/blob/main/versions/\(g.year).md") {
                        Link("What works", destination: u)
                    }
                }
                .font(.callout)
            }
            MacNotices(wizard: wizard)
            step(1, "Open your Autodesk Account", "Products and Services, then Revit. Older ones: Previous versions.") {
                Button("Open in browser") { NSWorkspace.shared.open(Self.account) }
            }
            step(2, "Download the installer, English, Windows 64-bit", files(g)) { EmptyView() }
            step(3, "Bring it here", "Do not open what you downloaded. Come back here when the download is done.") { EmptyView() }
            VStack(spacing: 12) {
                if working {
                    ProgressView().controlSize(.small)
                    Text("Reading the installer…").foregroundStyle(.secondary)
                } else {
                    if case .failed(let e) = wizard.state(.installer) {
                        Text(e).foregroundStyle(.red).textSelection(.enabled).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Drop the file or its folder here").foregroundStyle(targeted ? .primary : .secondary)
                    HStack {
                        Button("Look in Downloads") { choose(.downloadsDirectory) }
                        Button("Choose…") { picking = true }
                    }
                }
            }
            .padding(14).frame(maxWidth: .infinity, minHeight: 88)
            .background(targeted ? AnyShapeStyle(Color.accentColor.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.35)), in: RoundedRectangle(cornerRadius: 16))
            .padding(.leading, 36).padding(.top, -8)
        } footer: {
            Text("No download in your account? Ask your company's Autodesk admin.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel", role: .cancel) { env.router.close() }.keyboardShortcut(.cancelAction)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first, !working else { return false }
            choose(u); return true
        } isTargeted: { targeted = $0 }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .exe, .archive, .diskImage]) { r in
            if case .success(let u) = r { choose(u) }
        }
    }

    private func choose(_ u: URL) { Task { await wizard.chooseInstaller(u) } }

    private func files(_ g: InstallerGuide) -> LocalizedStringKey {
        if g.parts == 1 { return "One small file, **\(g.file)** (\(g.size)). The launcher downloads the rest." }
        let last = "…_00\(g.parts)_00\(g.parts).sfx.exe"
        return g.size.isEmpty ? "All \(g.parts) files, from **\(g.file)** to **\(last)**."
            : "All \(g.parts) files (\(g.size) together), from **\(g.file)** to **\(last)**."
    }

    private func step<B: View>(_ n: Int, _ title: LocalizedStringKey, _ text: LocalizedStringKey?, @ViewBuilder _ button: () -> B) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(n)).font(.callout.bold()).frame(width: 24, height: 24).background(Circle().fill(.quaternary))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).padding(.top, 3)
                if let t = text { Text(t).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            button()
        }
    }
}

// MARK: ready to install

private struct InstallPage: View {
    @Bindable var wizard: WizardModel
    let app: AppModel
    let env: AppEnvironment
    @State private var refusal: String?

    var body: some View {
        if let i = wizard.installer {
            let y = String(i.year), short = !wizard.shortOfSpace.isEmpty
            SheetPage(title: "Install Revit \(y)",
                      subtitle: i.info.complete ? "Takes 10–30 minutes. Keep the Mac plugged in."
                          : "Takes 10–30 minutes, plus a download of 11–15 GB. Keep the Mac plugged in.") {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3).frame(width: 20).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Installer found").font(.headline)
                            Text(place(i)).font(.callout).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button("Change…") { wizard.back() }
                    }
                    .padding(16)
                    Divider().padding(.leading, 48)
                    check.padding(16)
                }
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
                DisclosureGroup("Advanced") {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        TextField("Name", text: $wizard.bottleName, prompt: Text("rvt\(y)-a")).labelsHidden().frame(width: 160)
                        Text("The name of this Revit on your Mac, for when you have several.").font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(.top, 8)
                }
                LicenseNotice(button: short ? String(localized: "Install Anyway") : String(localized: "Install Revit \(y)")).font(.callout).foregroundStyle(.secondary)
                if let r = refusal { Text(r).foregroundStyle(.red).textSelection(.enabled) }
            } footer: {
                Spacer()
                Button("Cancel", role: .cancel) { env.router.close() }.keyboardShortcut(.cancelAction)
                Button(short ? "Install Anyway" : "Install Revit \(y)") { install() }.keyboardShortcut(short ? nil : .defaultAction)
                    .disabled(wizard.state(.install) != .open)
            }
            .task(id: wizard.checkDue) {
                guard wizard.checkDue != nil else { return }
                try? await Task.sleep(for: .milliseconds(500))   // a name being typed
                guard !Task.isCancelled else { return }
                Task { await wizard.runCheck() }   // its own task: a started check makes checkDue nil, which ends this one
            }
        }
    }

    private var check: some View {
        let s = wizard.state(.check)
        return HStack(alignment: .top, spacing: 12) {
            mark(s)
            VStack(alignment: .leading, spacing: 6) {
                switch s {
                case .done, .warning:
                    let short = wizard.shortOfSpace
                    if !short.isEmpty {
                        Text("There may not be enough disk space").font(.headline)
                        ForEach(short, id: \.self) { Text(space($0)).font(.callout).fixedSize(horizontal: false, vertical: true) }
                        HStack {
                            Button("Manage Storage…") { NSWorkspace.shared.open(Self.storage) }
                            Button("Check again") { Task { await wizard.runCheck() } }
                        }
                    }
                    if short.isEmpty || !wizard.otherWarnings.isEmpty {
                        Text(wizard.checkWarnings.isEmpty ? "Everything is ready" : "Read this before you install").font(.headline)
                    }
                    ForEach(wizard.otherWarnings, id: \.self) { w in
                        Text(w).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                case .failed(let e):
                    Text(wizard.offersSourceChoice ? "Unpacked files of another installer are here" : "Not ready yet").font(.headline)
                    Text(wizard.offersSourceChoice ? String(localized: "They were left by an earlier install. Unpack again to install the version you chose now.") : e).font(.callout).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if wizard.offersSourceChoice {
                            Button("Unpack again") { Task { await wizard.choose(.reextract) } }
                            Button("Use the unpacked files") { Task { await wizard.choose(.reuseExtracted) } }
                        } else {
                            Button("Check again") { Task { await wizard.runCheck() } }
                        }
                    }
                case .waiting:
                    if app.isBusy {
                        Text("Waiting for another task").font(.headline)
                        if let b = wizard.busyText { Text(b).font(.callout).foregroundStyle(.secondary) }
                    } else {
                        Text("Use only letters, digits, - and _ in the name").font(.headline)
                    }
                case .open, .working:
                    Text("Checking that everything is ready…").font(.headline)
                }
            }
            Spacer()
        }
    }

    @ViewBuilder private func mark(_ s: RowState) -> some View {
        Group {
            switch s {
            case .done, .warning:
                if wizard.checkWarnings.isEmpty { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                else { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
            case .waiting: Image(systemName: "clock").foregroundStyle(.secondary)
            case .open, .working: ProgressView().controlSize(.small)
            }
        }
        .font(.title3).frame(width: 20).accessibilityHidden(true)
    }

    private static let storage = URL(string: "x-apple.systempreferences:com.apple.settings.Storage")!

    private func space(_ s: SpaceShort) -> LocalizedStringKey {
        switch s.holds {
        case .revit?: return "The disk Revit goes to has \(s.free) GB free, and Revit can take up to \(s.need) GB. Free about \(s.missing) GB there, then check again."
        case .installers?: return "The disk with the installer files has \(s.free) GB free, and they can take up to \(s.need) GB. Free about \(s.missing) GB there, then check again."
        case .both?: return "The disk Revit and the installer files go to has \(s.free) GB free, and they can take up to \(s.need) GB. Free about \(s.missing) GB there, then check again."
        case nil: break
        }
        return "The install can take up to \(s.need) GB, and this Mac has \(s.free) GB free. Free about \(s.missing) GB, then check again. If the disk fills up, the install stops."
    }

    /// Which installer was taken: a folder may hold others.
    private func place(_ i: InstallerChoice) -> String {
        let folder = (i.folder.path as NSString).abbreviatingWithTildeInPath
        return i.info.files.count == 1 ? "\(folder)/\(i.info.files[0].name)" : folder
    }

    private func install() {
        refusal = nil
        Task {
            do { try await wizard.install() }
            catch { refusal = app.engineError ?? app.busyText.map { String(localized: "Busy: \($0)") } ?? "\(error)" }
        }
    }
}

/// One install: its phases, then the end. Only that run: once another one is watched, Activity has it.
struct InstallProgressView: View {
    let ctx: URL
    let app: AppModel
    let env: AppEnvironment
    var reopened = false                       // from Details: Done puts the failure away, as Close does in Activity
    @State private var refusal: String?
    @State private var cancelling = false

    var body: some View {
        if let w = app.watched, w.ctx == ctx {
            run(w)
        } else {
            VStack(spacing: 14) {
                Text("The install is in Activity.").font(.headline)
                HStack {
                    Button("Show Activity") { env.router.close { env.router.open(.run) } }
                    Button("Done") { env.router.close() }.keyboardShortcut(.defaultAction)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func run(_ w: WatchedRun) -> some View {
        let year = (w.state.year ?? w.record?.request.year).map(String.init) ?? ""
        let bottle = w.state.bottle ?? w.record?.request.bottle ?? ""
        let ended = !(w.phase == .running || w.phase == .finishing)
        let ok = w.succeeded && w.state.end?.kind == .ok
        let title = InstallPhases.title(w.state.command ?? w.record?.request.arguments.first ?? "", year, end: w.state.end?.kind, interrupted: ended)
        let messages = w.state.messages.filter { !ended || $0.level != "error" || w.state.end?.kind == .partial }   // a failure's text is in the result above
        return SheetPage(title: "\(title)",
                         subtitle: ok ? "It is in this app and in the Applications folder of your home folder." : ended ? nil : "You can close this window: the install goes on, and a notification says when it ends. Keep the Mac plugged in.") {
            if ended && !ok { ResultView(app: app, env: env, run: w, nav: .sheet(app, env)) }
            VStack(spacing: 0) {
                ForEach(Array(InstallPhases.make(w.state, ended: ended).enumerated()), id: \.element.id) { i, p in
                    if i > 0 { Divider().padding(.leading, 48) }
                    phaseRow(p)
                }
            }
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
            ForEach(Array(messages.enumerated()), id: \.offset) { _, m in
                Label { Text(m.text).textSelection(.enabled) } icon: {
                    Image(systemName: m.level == "error" ? "xmark.octagon" : "exclamationmark.triangle").foregroundStyle(m.level == "error" ? .red : .orange)
                }
                .font(.callout)
            }
        } footer: {
            buttons(w, ended: ended, ok: ok, year: Int(year), bottle: bottle)
        }
    }

    private func phaseRow(_ p: Phase) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                mark(p.state).frame(width: 20)
                Text(p.title).fontWeight(p.state == .running ? .semibold : .regular).foregroundStyle(p.state == .todo ? .secondary : .primary)
                Spacer()
                if p.state != .done { Text(p.detail).font(.callout).monospacedDigit().foregroundStyle(.secondary).lineLimit(1) }
            }
            if p.state == .running, let pc = p.percent { ProgressView(value: Double(pc), total: 100).padding(.leading, 32) }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
    }

    @ViewBuilder private func mark(_ s: Phase.State) -> some View {
        switch s {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Done")
        case .running: ProgressView().controlSize(.small).accessibilityLabel("In progress")
        case .partial: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel("Done with problems")
        case .stopped: Image(systemName: "stop.circle").foregroundStyle(.orange).accessibilityLabel("Not finished")
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
        case .skipped: Image(systemName: "minus.circle").foregroundStyle(.secondary).accessibilityLabel("Skipped")
        case .todo: Image(systemName: "circle").foregroundStyle(.tertiary).accessibilityLabel("Not started")
        }
    }

    @ViewBuilder private func buttons(_ w: WatchedRun, ended: Bool, ok: Bool, year: Int?, bottle: String) -> some View {
        Group {
            Button("Show details") { env.router.close { env.router.open(.run) } }
            Spacer()
            if !ended {
                if let r = refusal { Text(r).foregroundStyle(.secondary) }
                if w.phase == .finishing { Text("Finishing…").foregroundStyle(.secondary) }
                Button("Stop install") { cancel() }.disabled(cancelling || w.phase == .finishing)
                Button("Close") { env.router.close() }.keyboardShortcut(.defaultAction)
            } else if ok, let y = year {
                Button("Choose add-ins…") { env.router.close { env.router.open(.addins(BottleRef(year: y, bottle: bottle))) } }
                Button("Done") { env.router.close() }
                Button("Open Revit \(String(y))") {
                    // a fresh install is always due for the hint: it comes at once, before any sheet that waited
                    let req = OpenRequest(year: y, bottle: bottle)
                    env.router.close {
                        if SignInHint(defaults: .standard).isOff { Task { await RevitActions.start(app: app, year: y, bottle: bottle, viewer: false) } }
                        else { env.router.show(.signIn(req)) }
                    }
                }.keyboardShortcut(.defaultAction)
            } else {
                Button("Done") { env.router.close(); if reopened { app.dismissFailure() } }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private func cancel() {
        guard Confirm.stopInstall(app.watched?.record?.request) else { return }
        cancelling = true
        Task {
            if case .refused(let why) = await app.cancel(ctx) { refusal = why } else { refusal = nil }
            cancelling = false
        }
    }
}

/// How this Revit signs in: before its first Open after an install, and again whenever asked for (guide).
struct SignInSheet: View {
    let app: AppModel
    let env: AppEnvironment
    let request: OpenRequest
    var guide = false
    @State private var never = false

    var body: some View {
        let bottles = app.status?.bottles ?? []
        let b = bottles.first { $0.name == request.bottle }
        let t = SignInText.make(bottle: request.bottle, signin: b?.support?.signin ?? "",
                                idmgrBottles: bottles.filter { $0.support?.signin == "idmgr" }.map(\.name))
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(guide ? "How to sign in to Revit \(String(request.year))" : "One thing to know about signing in").font(.title2.bold())
                Text(t.browser ? "Revit signs in through your Mac's browser. At the end, the browser asks which app should open the link."
                     : "Revit \(String(request.year)) signs in in its own window.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(t.steps.enumerated()), id: \.offset) { i, s in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text("\(i + 1)").font(.callout.bold()).frame(width: 24, height: 24).background(Circle().fill(.quaternary))
                        Text(s).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let n = t.note {
                Label(n, systemImage: "info.circle").font(.callout).fixedSize(horizontal: false, vertical: true)
                    .padding(12).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                if guide {
                    Spacer()
                    Button("Done") { env.router.close() }.keyboardShortcut(.defaultAction)
                } else {
                    Toggle("Don't show this again", isOn: $never)
                    Spacer()
                    Button("Cancel", role: .cancel) { env.router.close() }.keyboardShortcut(.cancelAction)
                    Button(request.viewer ? "Open Revit Viewer" : "Open Revit \(String(request.year))") { open() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24).frame(width: 600, alignment: .topLeading)
    }

    private func open() {
        let hint = SignInHint(defaults: .standard)
        if never { hint.turnOff() }
        let r = request, app = app, env = env
        env.router.close {
            Task {
                await app.refresh()   // the run record of a fresh install may have come only now
                hint.mark(bottle: r.bottle, builtTime: app.status?.bottles.first { $0.name == r.bottle }?.built?.time)
                env.signingIn.insert(r.bottle)
                await RevitActions.start(app: app, year: r.year, bottle: r.bottle, viewer: r.viewer)
            }
        }
    }
}

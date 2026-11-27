import AppKit
import KettikCore
import SwiftUI

/// Settings, launch and log of one game. Changes are saved immediately.
struct GameDetailView: View {
    @EnvironmentObject private var model: AppModel
    private let profileID: UUID
    @State private var draft: GameProfile
    @State private var argumentsText: String
    @State private var overridesText: String
    @State private var environmentText: String
    @State private var logText = ""
    @State private var showPicker = false
    @State private var confirmDelete = false
    @State private var reportCopied = false
    @State private var pendingComponent: WindowsComponent?

    init(profile: GameProfile) {
        profileID = profile.id
        _draft = State(initialValue: profile)
        _argumentsText = State(initialValue: ArgumentText.join(profile.arguments))
        _overridesText = State(initialValue: KeyValueText.format(profile.dllOverrides))
        _environmentText = State(initialValue: KeyValueText.format(profile.environment, separator: "\n"))
    }

    private var isRunning: Bool { model.running.contains(profileID) }
    private var bottle: Bottle? { model.bottle(named: draft.bottle) }
    private var usesDXVK: Bool { bottle?.graphics == .dxvk }
    private var syncSupport: SyncSupport { model.syncSupport(forBottle: draft.bottle) }
    private var diagnoses: [Diagnosis] { LogDiagnostics.diagnose(logText) }
    /// Components Kettik installs itself that the game is missing and its bottle doesn't have yet.
    private var missingComponents: [WindowsComponent] {
        LogDiagnostics.neededComponents(logText).filter { !model.hasComponent($0, bottle: draft.bottle) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            VSplitView {
                settings.frame(minHeight: 220)
                logPane.frame(minHeight: 140)
            }
        }
        .onChange(of: draft) { _, new in model.update(new) }
        .onChange(of: argumentsText) { _, text in draft.arguments = ArgumentText.split(text) }
        .onChange(of: overridesText) { _, text in draft.dllOverrides = KeyValueText.parse(text) }
        .onChange(of: environmentText) { _, text in
            draft.environment = KeyValueText.parse(text, separators: .newlines)
        }
        .task(id: isRunning) { await followLog() }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { draft.executable = url.path }
        }
        .confirmationDialog("Remove “\(draft.name)” from the list?", isPresented: $confirmDelete) {
            Button("Remove from List", role: .destructive) { model.deleteGame(profileID) }
        } message: {
            Text("Only the launch settings are removed. The game files and the bottle stay in place.")
        }
    }

    /// Note under the sync toggles: what this bottle's build supports.
    private var syncHint: String {
        switch (syncSupport.esync, syncSupport.msync) {
        case (false, false):
            return "This bottle's Wine build supports neither ESync nor MSync."
        case (true, false):
            return "ESync noticeably speeds up games that use many threads. This build doesn't support MSync."
        case (false, true):
            return "MSync noticeably speeds up games that use many threads. This build doesn't support ESync."
        case (true, true):
            return "Both noticeably speed up games that use many threads. ESync is more stable, "
                + "MSync is faster but can stutter. All games in a bottle run in the same mode."
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(draft.name).font(.title2.bold()).lineLimit(1)
                Text(model.statusText(for: profileID)).foregroundStyle(.secondary)
            }
            Spacer()
            if isRunning {
                Button(role: .destructive) { model.stop(profileID) } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .controlSize(.large)
            } else {
                Button { model.launch(profileID) } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(bottle == nil)
            }
        }
        .padding(16)
    }

    private var settings: some View {
        Form {
            Section("Game") {
                TextField("Name", text: $draft.name)
                LabeledContent(".exe File") {
                    HStack {
                        Text(draft.executable).lineLimit(1).truncationMode(.middle)
                        Button("Choose…") { showPicker = true }
                    }
                }
                Picker("Bottle", selection: $draft.bottle) {
                    if bottle == nil { Text("\(draft.bottle) (not found)").tag(draft.bottle) }
                    ForEach(model.bottles) { item in
                        Text("\(item.name) — \(item.graphics.displayName)").tag(item.name)
                    }
                }
                TextField("Launch Arguments", text: $argumentsText, prompt: Text("e.g. -windowed"))
            }
            Section("Performance") {
                Toggle("FPS counter over the game (Metal HUD)", isOn: $draft.metalHUD)
                Toggle("ESync — fast thread synchronization", isOn: $draft.esync)
                    .disabled(!syncSupport.esync)
                Toggle("MSync — the same, macOS variant", isOn: $draft.msync)
                    .disabled(!syncSupport.msync)
                Text(syncHint).font(.caption).foregroundStyle(.secondary)
                TextField("FPS Limit", value: $draft.frameRateLimit, format: .number,
                          prompt: Text("unlimited"))
                    .disabled(!usesDXVK)
                Toggle("Compile shaders in the background — less stutter", isOn: $draft.dxvkAsync)
                    .disabled(!usesDXVK)
                if !usesDXVK {
                    Text("The FPS limit and background shaders only work in DXVK bottles.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Advanced") {
                TextField("DLL Overrides", text: $overridesText,
                          prompt: Text("d3dcompiler_47=n,b; xinput1_3=n"))
                TextField("Environment Variables", text: $environmentText,
                          prompt: Text("NAME=value, one per line"), axis: .vertical)
                    .lineLimit(2...5)
            }
            Section {
                Button("Remove Game from List…", role: .destructive) { confirmDelete = true }
                    .disabled(isRunning)
            }
        }
        .formStyle(.grouped)
    }

    private var logPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Last Launch Log").font(.headline)
                Spacer()
                Button(reportCopied ? "Copied" : "Copy Report") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.diagnosticReport(for: profileID), forType: .string)
                    reportCopied = true
                }
                .help("Copies system details, game settings and the end of the log to the clipboard")
                Button("Refresh") {
                    logText = model.logTail(for: profileID)
                    reportCopied = false
                }
                Button("Show in Finder") {
                    if let url = model.logFile(for: profileID) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                }
                .disabled(model.logFile(for: profileID) == nil)
            }
            ForEach(diagnoses) { item in
                VStack(alignment: .leading, spacing: 2) {
                    Label(item.title, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout.bold())
                    Text(item.advice).font(.callout).foregroundStyle(.secondary)
                }
            }
            if bottle != nil {
                ForEach(missingComponents, id: \.id) { component in
                    Button("Install \(component.displayName) into bottle “\(draft.bottle)”…") {
                        pendingComponent = component
                    }
                    .disabled(model.busy != nil || isRunning)
                }
            }
            ScrollView {
                Text(logText.isEmpty ? "The log will appear after the first launch." : logText)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(logText.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
        .padding(12)
        .confirmationDialog(
            "Install \(pendingComponent?.displayName ?? "")?",
            isPresented: Binding(get: { pendingComponent != nil }, set: { if !$0 { pendingComponent = nil } }),
            presenting: pendingComponent
        ) { component in
            Button("Download and Install") {
                Task { await model.install(component, bottle: draft.bottle) }
            }
        } message: { component in
            Text(AppModel.installPrompt(component, bottle: draft.bottle))
        }
    }

    /// While the game is running, re-reads the end of the log every second; reads it one last time after it finishes.
    private func followLog() async {
        logText = model.logTail(for: profileID)
        while isRunning, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            logText = model.logTail(for: profileID)
        }
    }
}

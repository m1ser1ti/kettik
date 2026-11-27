import KettikCore
import SwiftUI

/// Main window: the game list on the left, settings and log of the selected game on the right.
public struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @State private var showAddGame = false
    @State private var showBottles = false

    public init() {}

    public var body: some View {
        NavigationSplitView {
            List(selection: $model.selection) {
                ForEach(model.profiles) { profile in
                    GameRow(profile: profile, running: model.running.contains(profile.id))
                        .tag(profile.id)
                }
            }
            .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
            .overlay {
                if model.profiles.isEmpty {
                    ContentUnavailableView(
                        "No games yet", systemImage: "gamecontroller",
                        description: Text("Press “+” to add a Windows game"))
                }
            }
            .toolbar {
                ToolbarItem {
                    Button { showAddGame = true } label: { Label("Add Game", systemImage: "plus") }
                        .help("Add Game")
                }
            }
        } detail: {
            if model.runtimes.isEmpty {
                ContentUnavailableView(
                    "Wine not found", systemImage: "exclamationmark.triangle",
                    description: Text("Wine builds are expected in one of these directories:\n"
                        + model.manager.locator.toolsDirectories.map(\.path).joined(separator: "\n")))
            } else if let id = model.selection, let profile = model.profile(id) {
                GameDetailView(profile: profile).id(id)
            } else {
                ContentUnavailableView("Choose a game", systemImage: "gamecontroller",
                                       description: Text("Or add a new one with the “+” button"))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { showBottles = true } label: { Label("Bottles", systemImage: "shippingbox") }
                    .help("Bottles are separate Windows environments for games")
            }
        }
        .sheet(isPresented: $showAddGame) { AddGameSheet(showBottles: $showBottles) }
        .sheet(isPresented: $showBottles) { BottlesSheet() }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
        .overlay(alignment: .bottom) {
            if let busy = model.busy {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(busy)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 16)
            }
        }
    }
}

struct GameRow: View {
    let profile: GameProfile
    let running: Bool

    var body: some View {
        HStack {
            Image(systemName: running ? "play.circle.fill" : "gamecontroller")
                .foregroundStyle(running ? Color.green : Color.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(profile.name).lineLimit(1)
                Text(profile.bottle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
    }
}

/// Add game sheet: name, .exe file and bottle.
struct AddGameSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Binding var showBottles: Bool
    @State private var name = ""
    @State private var executable = ""
    @State private var bottle = ""
    @State private var showPicker = false
    @State private var suggestion: BottleSuggestion?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Game").font(.title2.bold())
            if model.bottles.isEmpty {
                Text("You need a bottle first — a separate Windows environment the game will live in.")
                    .foregroundStyle(.secondary)
                Button("Create Bottle “main”") {
                    Task {
                        guard let runtime = model.runtimes.first else { return }
                        if await model.createBottle(name: "main", runtimeID: runtime.id) { bottle = "main" }
                    }
                }
                .disabled(model.busy != nil || model.runtimes.isEmpty)
            } else {
                Form {
                    LabeledContent(".exe File") {
                        HStack {
                            Text(executable.isEmpty ? "not selected" : executable)
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(executable.isEmpty ? .secondary : .primary)
                            Button("Choose…") { showPicker = true }
                        }
                    }
                    TextField("Name", text: $name)
                    Picker("Bottle", selection: $bottle) {
                        ForEach(model.bottles) { item in
                            Text("\(item.name) — \(item.graphics.displayName)").tag(item.name)
                        }
                    }
                    if let suggestion {
                        Text(suggestion.note).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .formStyle(.grouped)
                .scrollDisabled(true)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    if model.addGame(name: name, executable: executable, bottle: bottle) != nil { dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || executable.isEmpty || bottle.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear { if bottle.isEmpty { bottle = model.bottles.first?.name ?? "" } }
        .onChange(of: model.bottles) { _, bottles in
            if !bottles.contains(where: { $0.name == bottle }) { bottle = bottles.first?.name ?? "" }
        }
        .fileImporter(isPresented: $showPicker, allowedContentTypes: [.item]) { result in
            guard case .success(let url) = result else { return }
            executable = url.path
            if name.isEmpty { name = url.deletingPathExtension().lastPathComponent }
            suggestion = model.bottleSuggestion(forExecutable: url.path)
            if let suggested = suggestion?.bottle { bottle = suggested }
        }
    }
}

/// Bottle management sheet: list, creation and deletion.
struct BottlesSheet: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var runtimeID = ""
    @State private var graphics: GraphicsBackend = .d3dmetal
    @State private var pendingDelete: Bottle?
    @State private var pendingInstall: Bottle?

    private var runtime: Runtime? { model.runtimes.first { $0.id == runtimeID } }
    private var options: [GraphicsBackend] { runtime.map(model.graphicsOptions) ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Bottles").font(.title2.bold())
            Text("A bottle is a separate Windows environment. One bottle can host several games.")
                .foregroundStyle(.secondary)

            if model.bottles.isEmpty {
                Text("No bottles yet").foregroundStyle(.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(model.bottles) { bottle in
                        HStack {
                            Image(systemName: "shippingbox")
                            VStack(alignment: .leading) {
                                Text(bottle.name)
                                Text("\(bottle.runtimeID) · \(bottle.graphics.displayName)")
                                    .font(.caption).foregroundStyle(.secondary)
                                if model.hasComponent(.vcrun2022, bottle: bottle.name) {
                                    Label("\(WindowsComponent.vcrun2022.displayName) installed", systemImage: "checkmark")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !model.hasComponent(.vcrun2022, bottle: bottle.name) {
                                Button("Install Visual C++…") { pendingInstall = bottle }
                                    .disabled(model.busy != nil)
                                    .help("Most games need the Visual C++ 2015–2022 libraries. Official Microsoft installer")
                            }
                            Button("Delete…", role: .destructive) { pendingDelete = bottle }
                                .disabled(model.busy != nil)
                        }
                        .padding(.vertical, 6)
                        Divider()
                    }
                }
                .confirmationDialog(
                    "Install \(WindowsComponent.vcrun2022.displayName) into “\(pendingInstall?.name ?? "")”?",
                    isPresented: Binding(get: { pendingInstall != nil }, set: { if !$0 { pendingInstall = nil } }),
                    presenting: pendingInstall
                ) { bottle in
                    Button("Download and Install") {
                        Task { await model.install(.vcrun2022, bottle: bottle.name) }
                    }
                } message: { bottle in
                    Text(AppModel.installPrompt(.vcrun2022, bottle: bottle.name))
                }
            }

            Form {
                Section("New Bottle") {
                    TextField("Name (Latin letters, digits, hyphen)", text: $name)
                    Picker("Wine Build", selection: $runtimeID) {
                        ForEach(model.runtimes) { Text($0.kind.displayName).tag($0.id) }
                    }
                    Picker("Graphics", selection: $graphics) {
                        ForEach(options, id: \.self) { Text($0.displayName).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            HStack {
                Button("Create") {
                    Task {
                        if await model.createBottle(name: name, runtimeID: runtimeID, graphics: graphics) { name = "" }
                    }
                }
                .disabled(name.isEmpty || runtime == nil || model.busy != nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if runtimeID.isEmpty { runtimeID = model.runtimes.first?.id ?? "" }
            if let first = options.first { graphics = first }
        }
        .onChange(of: runtimeID) { _, _ in
            if !options.contains(graphics), let first = options.first { graphics = first }
        }
        .confirmationDialog(
            "Delete bottle “\(pendingDelete?.name ?? "")”?",
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            presenting: pendingDelete
        ) { bottle in
            Button("Delete Permanently", role: .destructive) {
                Task { await model.deleteBottle(bottle.name) }
            }
        } message: { _ in
            Text("Everything installed in the bottle will be deleted: games, saves, settings. The profiles of these games will be removed too. This can't be undone.")
        }
    }
}

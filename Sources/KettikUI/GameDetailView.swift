import AppKit
import KettikCore
import SwiftUI

/// Настройки, запуск и лог одной игры. Изменения сохраняются сразу.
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
    /// Чего из того, что Kettik ставит сам, не хватает игре и ещё нет в её бутылке.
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
        .confirmationDialog("Убрать игру «\(draft.name)» из списка?", isPresented: $confirmDelete) {
            Button("Убрать из списка", role: .destructive) { model.deleteGame(profileID) }
        } message: {
            Text("Удалятся только настройки запуска. Файлы игры и бутылка останутся на месте.")
        }
    }

    /// Пояснение под переключателями синхронизации: что умеет сборка этой бутылки.
    private var syncHint: String {
        switch (syncSupport.esync, syncSupport.msync) {
        case (false, false):
            return "Сборка Wine этой бутылки не умеет ни ESync, ни MSync."
        case (true, false):
            return "ESync заметно ускоряет игры, которые активно используют потоки. MSync эта сборка не умеет."
        case (false, true):
            return "MSync заметно ускоряет игры, которые активно используют потоки. ESync эта сборка не умеет."
        case (true, true):
            return "Оба заметно ускоряют игры, которые активно используют потоки. ESync стабильнее, "
                + "MSync быстрее, но с ним бывают рывки. Все игры одной бутылки работают в одном режиме."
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
                    Label("Остановить", systemImage: "stop.fill")
                }
                .controlSize(.large)
            } else {
                Button { model.launch(profileID) } label: {
                    Label("Играть", systemImage: "play.fill")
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
            Section("Игра") {
                TextField("Название", text: $draft.name)
                LabeledContent("Файл .exe") {
                    HStack {
                        Text(draft.executable).lineLimit(1).truncationMode(.middle)
                        Button("Выбрать…") { showPicker = true }
                    }
                }
                Picker("Бутылка", selection: $draft.bottle) {
                    if bottle == nil { Text("\(draft.bottle) (не найдена)").tag(draft.bottle) }
                    ForEach(model.bottles) { item in
                        Text("\(item.name) — \(item.graphics.displayName)").tag(item.name)
                    }
                }
                TextField("Аргументы запуска", text: $argumentsText, prompt: Text("например: -windowed"))
            }
            Section("Производительность") {
                Toggle("Счётчик FPS поверх игры (Metal HUD)", isOn: $draft.metalHUD)
                Toggle("ESync — быстрая синхронизация потоков", isOn: $draft.esync)
                    .disabled(!syncSupport.esync)
                Toggle("MSync — то же, вариант для macOS", isOn: $draft.msync)
                    .disabled(!syncSupport.msync)
                Text(syncHint).font(.caption).foregroundStyle(.secondary)
                TextField("Ограничение FPS", value: $draft.frameRateLimit, format: .number,
                          prompt: Text("без ограничения"))
                    .disabled(!usesDXVK)
                Toggle("Компилировать шейдеры в фоне — меньше рывков", isOn: $draft.dxvkAsync)
                    .disabled(!usesDXVK)
                if !usesDXVK {
                    Text("Ограничение FPS и фоновые шейдеры работают только в бутылках с DXVK.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Для опытных") {
                TextField("Переопределения DLL", text: $overridesText,
                          prompt: Text("d3dcompiler_47=n,b; xinput1_3=n"))
                TextField("Переменные окружения", text: $environmentText,
                          prompt: Text("ИМЯ=значение, по одной на строку"), axis: .vertical)
                    .lineLimit(2...5)
            }
            Section {
                Button("Убрать игру из списка…", role: .destructive) { confirmDelete = true }
                    .disabled(isRunning)
            }
        }
        .formStyle(.grouped)
    }

    private var logPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Лог последнего запуска").font(.headline)
                Spacer()
                Button(reportCopied ? "Скопировано" : "Скопировать отчёт") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.diagnosticReport(for: profileID), forType: .string)
                    reportCopied = true
                }
                .help("Копирует в буфер обмена сведения о системе, настройки игры и конец лога")
                Button("Обновить") {
                    logText = model.logTail(for: profileID)
                    reportCopied = false
                }
                Button("Показать в Finder") {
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
                    Button("Установить \(component.displayName) в бутылку «\(draft.bottle)»…") {
                        pendingComponent = component
                    }
                    .disabled(model.busy != nil || isRunning)
                }
            }
            ScrollView {
                Text(logText.isEmpty ? "Лог появится после первого запуска." : logText)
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
            "Установить \(pendingComponent?.displayName ?? "")?",
            isPresented: Binding(get: { pendingComponent != nil }, set: { if !$0 { pendingComponent = nil } }),
            presenting: pendingComponent
        ) { component in
            Button("Скачать и установить") {
                Task { await model.install(component, bottle: draft.bottle) }
            }
        } message: { component in
            Text(AppModel.installPrompt(component, bottle: draft.bottle))
        }
    }

    /// Пока игра запущена, раз в секунду перечитывает конец лога; после завершения читает его последний раз.
    private func followLog() async {
        logText = model.logTail(for: profileID)
        while isRunning, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            logText = model.logTail(for: profileID)
        }
    }
}

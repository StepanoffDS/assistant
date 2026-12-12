import AppKit
import SwiftUI

@MainActor
final class PomodoroSection: NSObject, AssistantSection, ObservableObject {
    let id = "pomodoro"
    let title = "Помодоро"
    let symbol = "timer"
    let unsavedChanges: String? = nil

    @Published private(set) var state = PomodoroState()
    @Published private(set) var now = Date.now
    @Published private(set) var location: ObsidianFolderLocation?
    @Published private(set) var folderError: String?
    @Published private(set) var deliveryError: String?
    @Published private(set) var storageError: String?
    @Published private(set) var loaded = false

    @Published var showSettings = false
    @Published var work = ""
    @Published var rest = ""
    @Published var settingsError: String?

    private let connection = PomodoroJournal.folderConnection()
    private let store = PomodoroStore.application
    private var delivering = false
    private var retryAfter = Date.distantPast

    override init() {
        super.init()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        open()
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self else { return }
                refresh()
            }
        }
    }

    func open() {
        restoreFolder()
        refresh(forceDelivery: true)
    }

    func dismissTransientUI() { showSettings = false }
    func discard() {}
    func save() -> Bool { true }

    func makeView(actions: SectionActions) -> AnyView {
        AnyView(PomodoroView(model: self) { self.chooseFolder(actions) })
    }

    func start(_ kind: PomodoroInterval.Kind) {
        perform { next, event in
            next.start(kind, at: event)
        }
    }

    func stop() {
        perform(endEarly: true) { _, _ in }
    }

    func setTask(_ task: String) {
        perform { next, _ in next.task = task }
    }

    func saveSettings(work: String, rest: String) throws {
        let settings = try PomodoroSettings(work: work, rest: rest)
        guard perform({ next, _ in next.settings = settings }) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    @objc private func didWake() {
        open()
    }

    private func chooseFolder(_ actions: SectionActions) {
        let picker = NSOpenPanel()
        picker.title = "Подключить журнал Помодоро"
        picker.message = "Выберите папку для журнала Помодоро. Можно выбрать пустую папку."
        picker.prompt = "Подключить"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.directoryURL = location?.url
        actions.chooseFolder(picker) { url in
            do {
                // Durably bind records to the current root before it can be changed.
                guard self.perform({ _, _ in }) else { return }
                self.location = try self.connection.connect(url)
                self.folderError = nil
                self.refresh(forceDelivery: true)
            } catch {
                self.folderError = error.localizedDescription
            }
        }
    }

    private func restoreFolder() {
        do {
            location = try connection.restore()
            folderError = nil
        } catch {
            location = nil
            folderError = error.localizedDescription
        }
    }

    private func refresh(forceDelivery: Bool = false) {
        if forceDelivery { retryAfter = .distantPast }
        perform { _, _ in }
    }

    @discardableResult
    private func perform(endEarly: Bool = false,
                         _ change: (inout PomodoroState, Date) -> Void) -> Bool {
        let event = Date.now
        if !loaded {
            do {
                state = try store.load()
                loaded = true
            } catch {
                storageError = "Не удалось прочитать локальное состояние Помодоро. \(error.localizedDescription)"
                return false
            }
        }
        if state.interval != nil { now = event }
        var next = state
        let bookmark = connection.savedBookmark
        let completed = next.settle(at: event, endEarly: endEarly, destination: bookmark)
        change(&next, event)
        if let bookmark { next.bindPending(to: bookmark) }
        guard persist(next) else { return false }
        if completed { NSSound.beep() }
        deliverIfNeeded(at: event)
        return true
    }

    private func persist(_ next: PomodoroState) -> Bool {
        do {
            if next != state {
                try store.save(next)
                state = next
                now = .now
            }
            storageError = nil
            return true
        } catch {
            storageError = "Не удалось сохранить локальное состояние Помодоро. \(error.localizedDescription)"
            return false
        }
    }

    private func deliverIfNeeded(at event: Date) {
        guard !delivering, event >= retryAfter else { return }
        let jobs = state.pending.filter { $0.destination != nil }
        guard !jobs.isEmpty else { return }

        delivering = true
        Task {
            let (delivered, failure) = await Task.detached(priority: .utility) {
                PomodoroJournal.deliver(jobs)
            }.value
            var next = state
            next.acknowledge(delivered)
            _ = persist(next)
            deliveryError = failure
            delivering = false
            retryAfter = failure == nil && !delivered.isEmpty ? .distantPast : .now.addingTimeInterval(5)
            if location == nil, connection.savedBookmark != nil { restoreFolder() }
        }
    }
}

private struct PomodoroView: View {
    @ObservedObject var model: PomodoroSection
    let chooseFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(model.title, systemImage: model.symbol)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.work = String(model.state.settings.workMinutes)
                    model.rest = String(model.state.settings.breakMinutes)
                    model.settingsError = nil
                    model.showSettings = true
                } label: {
                    Label("Длительность интервалов", systemImage: "gearshape").labelStyle(.iconOnly)
                }
                .accessibilityLabel("Длительность интервалов")
                .disabled(!model.loaded)
                .popover(isPresented: $model.showSettings, arrowEdge: .bottom) { settings }
            }
            VStack(spacing: 4) {
                Text(phase)
                    .foregroundStyle(.secondary)
                Text(PomodoroState.displayTime(model.state.remaining(at: model.now)))
                    .font(.system(size: 48, weight: .medium, design: .monospaced))
                    .accessibilityLabel("Осталось \(PomodoroState.displayTime(model.state.remaining(at: model.now)))")
            }
            .frame(maxWidth: .infinity)

            if model.state.interval?.kind != .rest {
                TextField("Название задачи (необязательно)", text: Binding(
                    get: { model.state.task }, set: { model.setTask($0) }
                ))
                .textFieldStyle(.roundedBorder)
                .disabled(!model.loaded)
            }

            HStack {
                if model.state.interval?.kind == .work {
                    Button("Прервать", action: model.stop)
                } else if model.state.interval?.kind == .rest {
                    Button("Закончить перерыв", action: model.stop)
                } else if model.state.breakAvailable {
                    Button("Начать перерыв") { model.start(.rest) }
                        .buttonStyle(.borderedProminent)
                    Button("Начать работу") { model.start(.work) }
                } else {
                    Button("Начать работу") { model.start(.work) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity)
            .disabled(!model.loaded)

            Divider()
            HStack {
                if let location = model.location {
                    Text(location.url.lastPathComponent)
                        .lineLimit(1)
                        .help(location.url.path)
                }
                Spacer()
                Button(model.location == nil ? "Подключить журнал" : "Выбрать папку…", action: chooseFolder)
            }
            .font(.callout)
            if !model.state.pending.isEmpty {
                Text("Ожидают записи в журнал: \(model.state.pending.count)")
                    .foregroundStyle(.secondary)
            }
            if let error = model.storageError ?? model.deliveryError ?? model.folderError {
                Text(error).foregroundStyle(.red)
            }
        }
    }

    private var phase: String {
        if model.state.interval?.kind == .work { return "Рабочий интервал" }
        if model.state.interval?.kind == .rest { return "Короткий перерыв" }
        return model.state.breakAvailable ? "Рабочий интервал завершён" : "Готов к работе"
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Длительность интервалов").font(.headline)
            Grid(alignment: .leading) {
                GridRow {
                    Text("Работа, мин")
                    TextField("Работа, мин", text: $model.work).labelsHidden().frame(width: 75)
                }
                GridRow {
                    Text("Перерыв, мин")
                    TextField("Перерыв, мин", text: $model.rest).labelsHidden().frame(width: 75)
                }
            }
            if let settingsError = model.settingsError { Text(settingsError).foregroundStyle(.red) }
            Button("Сохранить") {
                do {
                    try model.saveSettings(work: model.work, rest: model.rest)
                    model.showSettings = false
                } catch {
                    model.settingsError = model.storageError ?? error.localizedDescription
                }
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
        .frame(width: 270)
    }
}

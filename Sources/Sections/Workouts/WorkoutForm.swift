import SwiftUI

@MainActor
final class WorkoutForm: ObservableObject {
    @Published private(set) var location: ObsidianFolderLocation?
    @Published private(set) var date = WorkoutJournal.calendar.startOfDay(for: .now)
    @Published private(set) var snapshot: WorkoutSnapshot?
    @Published private(set) var draft = WorkoutDraft()
    @Published private(set) var error: String?
    @Published private(set) var saved = false
    @Published var showsCalendar = false
    @Published var calendarDate = Date.now

    private let connection: ObsidianFolderConnection

    init(connection: ObsidianFolderConnection) {
        self.connection = connection
    }

    var isDirty: Bool { snapshot.map { $0.draft != draft } ?? false }
    private var journal: WorkoutJournal? { location.map { WorkoutJournal(root: $0.url) } }

    func open() {
        do {
            location = try connection.restore()
            load(.now)
        } catch {
            location = nil
            load(.now)
            self.error = error.localizedDescription
        }
    }

    func connect(_ url: URL) {
        do {
            location = try connection.connect(url)
            load(date)
        } catch {
            self.error = error.localizedDescription
            saved = false
        }
    }

    func load(_ date: Date) {
        self.date = date
        error = nil
        saved = false
        do {
            let entry = try journal?.snapshot(for: date)
            snapshot = entry
            draft = entry?.draft ?? WorkoutDraft()
        } catch {
            snapshot = nil
            draft = WorkoutDraft()
            self.error = error.localizedDescription
        }
    }

    func edit<Value>(_ key: WritableKeyPath<WorkoutDraft, Value>, _ value: Value) {
        draft[keyPath: key] = value
        if !draft.isActive { draft.rating = nil }
        error = nil
        saved = false
    }

    func discard() {
        draft = snapshot?.draft ?? WorkoutDraft()
        error = nil
        saved = false
    }

    @discardableResult
    func save() -> Bool {
        guard let journal, let snapshot, isDirty else { return false }
        return persist { try journal.save(draft, for: date, replacing: snapshot) }
    }

    func clear() {
        guard let journal, let snapshot, snapshot.hasValues else { return }
        persist { try journal.clear(date: date, replacing: snapshot) }
    }

    @discardableResult
    private func persist(_ operation: () throws -> WorkoutSnapshot) -> Bool {
        do {
            let entry = try operation()
            snapshot = entry
            draft = entry.draft
            error = nil
            saved = true
            return true
        } catch {
            self.error = error.localizedDescription
            saved = false
            return false
        }
    }
}

struct WorkoutFormView: View {
    @ObservedObject var form: WorkoutForm
    let title: String
    let symbol: String
    let onDate: (Date) -> Void
    let onReload: () -> Void
    let onClear: () -> Void
    let onChooseFolder: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: symbol)
                        .font(.title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let location = form.location {
                        Text(location.isTestCopy ? "Тестовая копия журнала" : location.url.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                            .help(location.url.path)
                    } else {
                        Text("Журнал Obsidian")
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(form.location == nil ? "Подключить журнал" : "Выбрать папку…", action: onChooseFolder)
            }

            if form.location != nil {
                dateNavigation
                Divider()
            }

            if let snapshot = form.snapshot {
                workoutFields
                if snapshot.needsCorrection {
                    let types = snapshot.types.map(\.rawValue).joined(separator: ", ")
                    let rating = snapshot.fields["Оценка"].flatMap { $0.isEmpty ? nil : $0 } ?? "пусто"
                    Label("Проверьте исходную запись. Типы: \(types.isEmpty ? "пусто" : types). Оценка: \(rating).",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                }
            }

            if let error = form.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if form.saved {
                Label("Сохранено", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.green)
            }

            if form.location != nil {
                HStack {
                    Button("Перечитать", action: onReload)
                    if let snapshot = form.snapshot {
                        Button("Очистить запись", role: .destructive, action: onClear)
                            .disabled(!snapshot.hasValues)
                        Spacer()
                        Button("Сохранить") { form.save() }
                            .buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                            .disabled(!form.isDirty)
                    }
                }
            }
        }
    }

    private var dateNavigation: some View {
        HStack(spacing: 8) {
            Button { moveDay(-1) } label: { Image(systemName: "chevron.left") }
                .accessibilityLabel("Предыдущий день")
            Button { moveDay(1) } label: { Image(systemName: "chevron.right") }
                .accessibilityLabel("Следующий день")
                .disabled(WorkoutJournal.calendar.isDateInToday(form.date))
            Button {
                form.calendarDate = form.date
                form.showsCalendar = true
            } label: {
                Label(form.date.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU"))),
                      systemImage: "calendar")
            }
            .popover(isPresented: $form.showsCalendar) {
                VStack(alignment: .trailing, spacing: 10) {
                    DatePicker("Дата", selection: $form.calendarDate, in: ...Date.now, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .environment(\.locale, Locale(identifier: "ru_RU"))
                        .environment(\.calendar, WorkoutJournal.calendar)
                    Button("Открыть дату") {
                        form.showsCalendar = false
                        onDate(form.calendarDate)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(12)
                .frame(width: 290)
            }
            Spacer()
            Button("Сегодня") { onDate(.now) }
                .disabled(WorkoutJournal.calendar.isDateInToday(form.date))
        }
        .controlSize(.regular)
    }

    private var workoutFields: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Тип тренировки", selection: binding(\.type)) {
                Text("Без тренировки").tag(nil as WorkoutType?)
                ForEach(WorkoutType.allCases) { type in
                    Text(type.rawValue).tag(Optional(type))
                }
            }
            Toggle("Растяжка", isOn: binding(\.stretching))
            Picker("Оценка", selection: binding(\.rating)) {
                Text("Выбрать").tag(nil as Int?)
                ForEach(1...10, id: \.self) { rating in
                    Text(rating.formatted()).tag(Optional(rating))
                }
            }
            .disabled(!form.draft.isActive)
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<WorkoutDraft, Value>) -> Binding<Value> {
        Binding(get: { form.draft[keyPath: key] }, set: { form.edit(key, $0) })
    }

    private func moveDay(_ offset: Int) {
        if let date = WorkoutJournal.calendar.date(byAdding: .day, value: offset, to: form.date) {
            onDate(date)
        }
    }
}

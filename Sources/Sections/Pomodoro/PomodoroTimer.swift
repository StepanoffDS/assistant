import Foundation

struct PomodoroSettings: Codable, Equatable {
    var workMinutes = 25
    var breakMinutes = 5

    init() {}

    init(work: String, rest: String) throws {
        workMinutes = try Self.minutes(work)
        breakMinutes = try Self.minutes(rest)
    }

    private static func minutes(_ value: String) throws -> Int {
        guard let minutes = Int(value.trimmingCharacters(in: .whitespaces)),
              minutes > 0, minutes <= Int.max / 60 else {
            throw PomodoroError.invalidDuration
        }
        return minutes
    }
}

enum PomodoroError: LocalizedError {
    case invalidDuration, unavailableFolder, unsafePath, invalidDate
    case duplicateDay(String), invalidTable(String), conflict

    var errorDescription: String? {
        switch self {
        case .invalidDuration: "Укажите длительности целыми положительными числами."
        case .unavailableFolder: "Папка журнала Помодоро недоступна."
        case .unsafePath: "Путь заметки выходит за пределы подключённой папки или ведёт по символической ссылке."
        case .invalidDate: "Не удалось определить дату начала сессии."
        case .duplicateDay(let day): "В журнале несколько заголовков за \(day)."
        case .invalidTable(let day): "Проверьте структуру таблицы за \(day)."
        case .conflict: "Заметка меняется в другом приложении. Assistant повторит запись."
        }
    }
}

struct PomodoroStart: Codable, Equatable, Sendable {
    let day: String
    let time: String

    init(_ date: Date, calendar: Calendar) {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        time = String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

struct PomodoroRecord: Codable, Equatable, Sendable {
    enum Status: String, Codable, Sendable {
        case completed = "Завершён"
        case interrupted = "Прерван"
    }

    let id: UUID
    let start: PomodoroStart
    let seconds: Int
    let status: Status
    let task: String
    var destination: Data?
}

struct PomodoroInterval: Codable, Equatable {
    enum Kind: String, Codable { case work, rest }

    let id: UUID
    let kind: Kind
    let startedAt: Date
    let deadline: Date
    let start: PomodoroStart
    let seconds: Int
}

struct PomodoroMenuBarTimer: Equatable {
    let kind: PomodoroInterval.Kind
    let minutes: Int
}

struct PomodoroState: Codable, Equatable {
    var settings = PomodoroSettings()
    private(set) var interval: PomodoroInterval?
    private(set) var breakAvailable = false
    var task = ""
    private(set) var pending: [PomodoroRecord] = []

    mutating func start(_ kind: PomodoroInterval.Kind, at now: Date,
                        calendar: Calendar = Calendar(identifier: .gregorian)) {
        guard interval == nil, kind == .work || breakAvailable else { return }
        let seconds = (kind == .work ? settings.workMinutes : settings.breakMinutes) * 60
        interval = PomodoroInterval(id: UUID(), kind: kind, startedAt: now,
                                    deadline: now.addingTimeInterval(Double(seconds)),
                                    start: PomodoroStart(now, calendar: calendar), seconds: seconds)
        breakAvailable = false
    }

    @discardableResult
    mutating func settle(at now: Date, endEarly: Bool = false, destination: Data?) -> Bool {
        guard let interval, endEarly || now >= interval.deadline else { return false }
        self.interval = nil
        guard interval.kind == .work else { return false }

        let completed = now >= interval.deadline
        let elapsed = now.timeIntervalSince(interval.startedAt)
        let seconds = completed ? interval.seconds : Self.wholeSeconds(elapsed, limit: interval.seconds)
        pending.append(PomodoroRecord(id: interval.id, start: interval.start, seconds: seconds,
                                      status: completed ? .completed : .interrupted,
                                      task: task.trimmingCharacters(in: .whitespacesAndNewlines),
                                      destination: destination))
        task = ""
        breakAvailable = completed
        return completed
    }

    mutating func bindPending(to destination: Data) {
        for index in pending.indices where pending[index].destination == nil {
            pending[index].destination = destination
        }
    }

    mutating func acknowledge(_ ids: Set<UUID>) {
        pending.removeAll { ids.contains($0.id) }
    }

    func remaining(at now: Date) -> Int {
        guard let interval else { return (breakAvailable ? settings.breakMinutes : settings.workMinutes) * 60 }
        return Self.wholeSeconds(ceil(interval.deadline.timeIntervalSince(now)), limit: interval.seconds)
    }

    func menuBarTimer(at now: Date) -> PomodoroMenuBarTimer? {
        guard let interval else { return nil }
        let seconds = remaining(at: now)
        guard seconds > 0 else { return nil }
        return PomodoroMenuBarTimer(kind: interval.kind, minutes: (seconds - 1) / 60 + 1)
    }

    static func displayTime(_ seconds: Int) -> String {
        String(format: "%02lld:%02lld", Int64(seconds / 60), Int64(seconds % 60))
    }

    private static func wholeSeconds(_ value: TimeInterval, limit: Int) -> Int {
        if value >= Double(limit) { return limit }
        return Int(max(0, value))
    }
}

struct PomodoroStore {
    let file: URL

    static var application: Self {
        PomodoroStore(file: URL.applicationSupportDirectory
            .appending(path: Bundle.main.bundleIdentifier ?? "local.assistant.prototype", directoryHint: .isDirectory)
            .appending(path: "Pomodoro.json"))
    }

    func load() throws -> PomodoroState {
        do {
            return try JSONDecoder().decode(PomodoroState.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return PomodoroState()
        }
    }

    func save(_ state: PomodoroState) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
    }
}

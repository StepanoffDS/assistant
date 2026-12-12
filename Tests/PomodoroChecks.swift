import Foundation

@main
struct PomodoroChecks {
    private static let start = Date(timeIntervalSince1970: 1_768_000_000)

    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "Assistant-Pomodoro-\(UUID())")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }

        try settings()
        print("AT-P01 прошёл")
        try finishing()
        print("AT-P02 прошёл")
        try calendarBoundaries(in: temp)
        print("AT-P03 прошёл")
        try dailyTables(in: temp)
        print("AT-P04 прошёл")
        try restoreAndRetry(in: temp)
        print("AT-P05 прошёл")
        try externalChanges(in: temp)
        print("AT-P06 прошёл")
        try escapedTask(in: temp)
        print("AT-P07 прошёл")
        try shortBreak(in: temp)
        print("AT-P08 прошёл")
        try menuBarTimer()
        print("Индикация таймера в строке меню прошла проверку")
        try independentConnections(in: temp)
        print("Подключения «Тренировок» и «Помодоро» независимы")
    }

    static func menuBarTimer() throws {
        var state = PomodoroState()
        try check(state.menuBarTimer(at: start) == nil, "До старта индикации нет")
        state.start(.work, at: start)
        try check(state.menuBarTimer(at: start.addingTimeInterval(59.9)) == .init(kind: .work, minutes: 25),
                  "Неполная минута округляется вверх")
        try check(state.menuBarTimer(at: start.addingTimeInterval(60)) == .init(kind: .work, minutes: 24),
                  "На границе минуты значение обновляется")
        let deadline = start.addingTimeInterval(1500)
        try check(state.menuBarTimer(at: deadline.addingTimeInterval(-0.1)) == .init(kind: .work, minutes: 1),
                  "До окончания показывается одна минута")
        try check(state.menuBarTimer(at: deadline) == nil, "Истёкший интервал скрывается")
        state.settle(at: deadline, destination: nil)
        try check(state.menuBarTimer(at: deadline) == nil, "Ожидание перерыва не отображается")
        state.start(.rest, at: deadline)
        try check(state.menuBarTimer(at: deadline) == .init(kind: .rest, minutes: 5),
                  "Запущенный перерыв отображается отдельно")
        state.settle(at: deadline.addingTimeInterval(1), endEarly: true, destination: nil)
        try check(state.menuBarTimer(at: deadline.addingTimeInterval(1)) == nil, "Раннее завершение скрывает таймер")
    }

    static func settings() throws {
        var state = PomodoroState()
        try check(state.settings.workMinutes == 25 && state.settings.breakMinutes == 5, "Длительности по умолчанию")
        state.start(.work, at: start)
        let interval = state.interval
        state.settings = try PomodoroSettings(work: " 12 ", rest: "3")
        try check(state.interval == interval, "Длительность активного интервала сохранилась")
        _ = state.settle(at: start.addingTimeInterval(9), endEarly: true, destination: nil)
        try check(state.remaining(at: start) == 720, "После прерывания показана полная новая длительность")
        state.start(.work, at: start)
        try check(state.interval?.seconds == 720, "Следующий старт использует сохранённую длительность")
        for value in ["0", "-1", "1.5", "", String(Int.max)] {
            try fails { _ = try PomodoroSettings(work: value, rest: "3") }
            try fails { _ = try PomodoroSettings(work: "12", rest: value) }
        }
    }

    static func finishing() throws {
        for (offset, seconds, status) in [(92.8, 92, PomodoroRecord.Status.interrupted),
                                          (1500.0, 1500, .completed), (1560.0, 1500, .completed)] {
            var state = PomodoroState()
            state.task = "Черновик"
            state.start(.work, at: start)
            let id = state.interval?.id
            state.task = "Итог"
            let event = start.addingTimeInterval(offset)
            _ = state.settle(at: event, endEarly: true, destination: nil)
            _ = state.settle(at: event, endEarly: true, destination: nil)
            _ = state.settle(at: event.addingTimeInterval(1800), destination: nil)
            let record = state.pending.first
            try check(state.pending.count == 1 && record?.id == id, "UUID записан ровно один раз")
            try check(record?.status == status && record?.seconds == seconds && record?.task == "Итог",
                      "Статус, фактическое время и последнее название задачи")
        }
    }

    static func calendarBoundaries(in temp: URL) throws {
        let root = try directory("dates", in: temp)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try require(TimeZone(identifier: "Europe/Samara"))
        for (utc, day, time) in [
            ("2026-12-31T19:55:00Z", "2026-12-31", "23:55"),
            ("2026-12-31T20:00:00Z", "2027-01-01", "00:00"),
            ("2027-01-31T19:55:00Z", "2027-01-31", "23:55"),
            ("2027-01-31T20:00:00Z", "2027-02-01", "00:00"),
            ("2027-02-01T19:59:00Z", "2027-02-01", "23:59"),
            ("2027-02-01T20:00:00Z", "2027-02-02", "00:00")
        ] {
            let date = try require(ISO8601DateFormatter().date(from: utc))
            var state = PomodoroState()
            state.start(.work, at: date, calendar: calendar)
            _ = state.settle(at: date.addingTimeInterval(1500), destination: nil)
            let record = try require(state.pending.first)
            try check(record.start.day == day && record.start.time == time, "Сохранены локальные дата и время старта")
            try PomodoroJournal(root: root).append(record)
            let note = try read(month(day, in: root))
            try check(note.contains("## \(day)") && note.contains("| \(time) | 25:00 | Завершён |"), "Маршрут по дню старта")
        }
    }

    static func dailyTables(in temp: URL) throws {
        let root = try directory("days", in: temp)
        let journal = PomodoroJournal(root: root)
        let first = try record("Первая", start)
        let second = try record("Вторая", start.addingTimeInterval(70))
        let tomorrow = try record("Завтра", start.addingTimeInterval(86400))
        for result in [first, second, tomorrow] { try journal.append(result) }
        let content = try read(month(first.start.day, in: root))
        try check(count("## \(first.start.day)", in: content) == 1, "Один блок первого дня")
        try check(count("## \(tomorrow.start.day)", in: content) == 1, "Один блок второго дня")
        let blocks = content.components(separatedBy: "## ")
        try check(blocks.count == 3 && count("| Прерван |", in: blocks[1]) == 2
                  && blocks[2].contains(tomorrow.id.uuidString), "Записи разнесены по дням")
    }

    static func restoreAndRetry(in temp: URL) throws {
        let root = try directory("retry", in: temp)
        let destination = try root.bookmarkData(options: .minimalBookmark)
        let store = PomodoroStore(file: temp.appending(path: "Pomodoro.json"))
        var state = try store.load()
        state.start(.work, at: start)
        state.task = "Переживает перезапуск"
        try store.save(state)
        var restored = try store.load()
        try check(restored == state && restored.remaining(at: start.addingTimeInterval(30)) == 1470,
                  "Восстанавливаются отсчёт, задача и дедлайн")
        _ = restored.settle(at: start.addingTimeInterval(1700), destination: destination)
        try store.save(restored)
        let result = try require(restored.pending.first)
        let note = month(result.start.day, in: root)
        let blockedYear = note.deletingLastPathComponent()
        try Data().write(to: blockedYear)
        let failed = PomodoroJournal.deliver(restored.pending)
        try check(failed.delivered.isEmpty && failed.failure != nil, "Ошибка записи сообщается без подтверждения")
        try check(try store.load().pending == [result], "Очередь переживает ошибку записи")

        let later = start.addingTimeInterval(1)
        restored.start(.work, at: later)
        _ = restored.settle(at: later.addingTimeInterval(12), endEarly: true, destination: destination)
        try store.save(restored)
        try FileManager.default.removeItem(at: blockedYear)
        let delivery = PomodoroJournal.deliver(restored.pending)
        try check(delivery.failure == nil && delivery.delivered.count == 2, "После восстановления доставлены обе сессии")
        let before = try Data(contentsOf: note)

        // Simulate termination after the note was replaced, before queue acknowledgment.
        restored = try store.load()
        let replay = PomodoroJournal.deliver(restored.pending)
        try check(replay.delivered == delivery.delivered, "Повтор подтверждает уже записанные UUID")
        try check(try Data(contentsOf: note) == before, "Повтор не изменяет записанную заметку")
        restored.acknowledge(replay.delivered)
        try store.save(restored)
        try check(try store.load().pending.isEmpty, "Подтверждённые записи удалены из очереди")

        restored.start(.work, at: start)
        _ = restored.settle(at: start.addingTimeInterval(10), endEarly: true, destination: nil)
        restored.bindPending(to: destination)
        restored.bindPending(to: Data([123]))
        try check(restored.pending.first?.destination == destination, "Первый выбор привязывает запись, смена папки не перенаправляет")
    }

    static func externalChanges(in temp: URL) throws {
        let root = try directory("external", in: temp)
        let journal = PomodoroJournal(root: root)
        var state = PomodoroState()
        state.start(.work, at: start)
        _ = state.settle(at: start.addingTimeInterval(8), endEarly: true, destination: nil)
        let target = try require(state.pending.first)
        let note = month(target.start.day, in: root)
        try journal.append(record("Первичная строка", start))
        let initial = try read(note)
        let neighbor = "\n## 2026-01-01\n\nВнешняя правка\n"
        try Data((initial + neighbor).utf8).write(to: note)
        try journal.append(target)
        try check(try read(note).hasSuffix(neighbor), "Соседний блок остался без изменений")

        let failures = [
            initial + "\n## \(target.start.day)\n",
            initial.replacingOccurrences(of: "| --- | ---: | --- | --- |", with: "| повреждено |"),
            initial.replacingOccurrences(of: "| Прерван |", with: "| Прерван | 5-я ячейка |")
        ]
        for content in failures {
            try Data(content.utf8).write(to: note)
            try fails { try journal.append(target) }
            try check(try read(note) == content, "Некорректная заметка остаётся без изменений")
            try check(state.pending.contains(target), "Некорректная заметка не подтверждается")
        }

        let outside = try directory("outside", in: temp)
        let other = try directory("symlinks", in: temp)
        let yearLink = other.appending(path: String(target.start.day.prefix(4)))
        try FileManager.default.createSymbolicLink(at: yearLink, withDestinationURL: outside)
        try fails { try PomodoroJournal(root: other).append(target) }
        try check(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty,
                  "Год за пределами корня недоступен для записи")
        try FileManager.default.removeItem(at: yearLink)
        try FileManager.default.createDirectory(at: yearLink, withIntermediateDirectories: false)
        let dangling = outside.appending(path: "Новая заметка.md")
        try FileManager.default.createSymbolicLink(at: month(target.start.day, in: other), withDestinationURL: dangling)
        try fails { try PomodoroJournal(root: other).append(target) }
        try check(!FileManager.default.fileExists(atPath: dangling.path), "Висячая ссылка на заметку отклонена")
    }

    static func escapedTask(in temp: URL) throws {
        let root = try directory("escape", in: temp)
        let result = try record("А | **Б**\r\nВ <x> `тест`", start)
        let note = month(result.start.day, in: root)
        let journal = PomodoroJournal(root: root)
        try journal.append(result)
        try journal.append(result)
        let lines = try read(note).split(whereSeparator: \.isNewline)
        let records = lines.filter { $0.contains("<!-- pomodoro:") }
        let row = try require(records.first)
        try check(records.count == 1 && row.contains(result.id.uuidString) && count("|", in: String(row)) == 5,
                  "Название и UUID находятся в одной строке из четырёх ячеек")
        try check(row.contains("А &#124; &#42;&#42;Б&#42;&#42; В &#60;x&#62; &#96;тест&#96;"),
                  "Разметка и разделители представлены читаемым текстом")
    }

    static func shortBreak(in temp: URL) throws {
        let root = try directory("break", in: temp)
        let journal = PomodoroJournal(root: root)
        for endEarly in [false, true] {
            var state = PomodoroState()
            state.start(.work, at: start)
            _ = state.settle(at: start.addingTimeInterval(1500), destination: nil)
            try check(state.breakAvailable && state.interval == nil, "Перерыв ждёт явного старта")
            let entry = try require(state.pending.first)
            try journal.append(entry)
            let note = month(entry.start.day, in: root)
            let original = try read(note)
            state.start(.rest, at: start.addingTimeInterval(1501))
            try check(state.interval?.seconds == 300, "Перерыв длится пять минут")
            let active = try require(state.interval)
            _ = state.settle(at: active.deadline.addingTimeInterval(-100), destination: nil)
            try check(state.interval == active, "Перерыв продолжается до срока или кнопки")
            _ = state.settle(at: active.deadline.addingTimeInterval(endEarly ? -100 : 0), endEarly: endEarly, destination: nil)
            try check(state.interval == nil && !state.breakAvailable && state.pending == [entry], "Перерыв не попал в очередь")
            try check(try read(note) == original, "Перерыв не изменил журнал")
        }
    }

    static func independentConnections(in temp: URL) throws {
        let suite = "local.assistant.pomodoro.tests.\(UUID())"
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pomodoro = PomodoroJournal.folderConnection(defaults: defaults)
        let workouts = WorkoutJournal.folderConnection(defaults: defaults, testCopy: nil)
        let vault = try directory("Demo Vault", in: temp)
        _ = try directory("Dashboard", in: vault)
        let pomodoroRoot = try directory("🍅 Pomodoro", in: vault)
        let workoutsRoot = try directory("🥊 Workouts", in: vault)
        _ = try directory("📓 Journal", in: workoutsRoot)
        try check(try pomodoro.restore() == nil && workouts.restore() == nil, "Изначально обе папки отключены")
        _ = try pomodoro.connect(pomodoroRoot)
        try check(try workouts.restore() == nil, "Подключение Помодоро не подключает Тренировки")
        _ = try workouts.connect(workoutsRoot)
        try check(try pomodoro.restore()?.url.path == pomodoroRoot.path
                  && workouts.restore()?.url.path == workoutsRoot.path, "Восстанавливаются разные папки")
    }

    private static func record(_ task: String, _ date: Date) throws -> PomodoroRecord {
        var state = PomodoroState()
        state.task = task
        state.start(.work, at: date)
        _ = state.settle(at: date.addingTimeInterval(27), endEarly: true, destination: nil)
        return try require(state.pending.first)
    }

    private static func month(_ day: String, in root: URL) -> URL {
        root.appending(path: String(day.prefix(4))).appending(path: "\(day.prefix(7)).md")
    }

    private static func directory(_ name: String, in root: URL) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private static func read(_ note: URL) throws -> String {
        try String(contentsOf: note, encoding: .utf8)
    }

    private static func count(_ needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    private static func require<T>(_ value: T?, line: UInt = #line) throws -> T {
        guard let value else { throw Failure(message: "Ожидалось значение, строка \(line)") }
        return value
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw Failure(message: message) }
    }

    private static func fails(_ action: () throws -> Void, line: UInt = #line) throws {
        do { try action() } catch { return }
        throw Failure(message: "Ожидалась ошибка, строка \(line)")
    }

    private struct Failure: Error { let message: String }
}

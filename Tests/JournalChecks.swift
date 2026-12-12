import Foundation

@main
struct JournalChecks {
    private static let columns = ["Оценка", "Дата", "Растяжка", "Домашняя", "Бег",
                                  "Борьба", "Ударка", "День", "Лыжи", "Спарринг"]

    static func main() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "Assistant-\(UUID())").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try fixtures(at: directory)
        print("Проверки Markdown прошли")
        try folderConnection(at: directory)
        print("Проверки выбора и восстановления папки прошли")

        let args = CommandLine.arguments.dropFirst()
        if args.count == 2, let path = args.first, let day = args.last {
            let copy = directory.appending(path: "Copied Workouts")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
            try checkCopiedJournal(at: copy, day: day)
            print("На временной копии за \(day) изменена только строка выбранной даты")
        } else if !args.isEmpty {
            throw CheckError.failure("Ожидаются путь к копии журнала и дата YYYY-MM-DD.")
        }
    }

    private static func folderConnection(at directory: URL) throws {
        let suite = "local.assistant.tests.\(UUID())"
        guard let defaults = UserDefaults(suiteName: suite) else {
            throw CheckError.failure("Не удалось создать временные настройки")
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let copy = directory.appending(path: "Prototype Workouts", directoryHint: .isDirectory)
        let chosen = directory.appending(path: "Selected Workouts", directoryHint: .isDirectory)
        let connection = WorkoutJournal.folderConnection(defaults: defaults, testCopy: copy)
        try check(connection.restore() == nil, "Без сохранённой папки и копии журнал отключён")
        _ = try place(note("2024-02", rows: []), month: "2024-02", at: copy)
        try check(connection.restore()?.isTestCopy == true, "Копия обозначена как тестовая")

        let row = "| 8 | 2024-02-29 | + | | | | | Чт | | |"
        let file = try place(note("2024-02", rows: [row]), month: "2024-02", at: chosen)
        let original = try Data(contentsOf: file)
        let location = try connection.connect(chosen)
        try check(location.url.path == chosen.path && !location.isTestCopy, "Выбрана нужная папка")
        try check(defaults.data(forKey: "WorkoutJournalFolderBookmark") != nil,
                  "Сохраняется ключ подключения из предыдущей версии")

        let otherSection = ObsidianFolderConnection(
            bookmarkKey: "AnotherSectionFolderBookmark",
            defaults: defaults,
            testCopy: nil,
            checkedRoot: WorkoutJournal.checkedRoot,
            unavailableFolder: JournalError.unavailableFolder
        )
        try check(otherSection.restore() == nil, "Другой раздел не использует настройки тренировок")
        _ = try otherSection.connect(copy)
        try check(otherSection.restore()?.url.path == copy.path, "Другой раздел восстанавливает свою папку")

        let restored = try WorkoutJournal.folderConnection(defaults: defaults, testCopy: copy).restore()
        try check(restored?.url.path == chosen.path && restored?.isTestCopy == false, "Папка восстановилась из настроек")
        try check(WorkoutJournal(root: location.url).snapshot(for: date("2024-02-29")).draft.rating == 8,
                  "Форма читает выбранный журнал")
        try check(Data(contentsOf: file) == original, "Подключение не редактирует заметки")
        try fails(with: .unavailableFolder) { try connection.connect(directory.appending(path: "Unavailable")) }
        try check(connection.restore()?.url.path == chosen.path, "Неверная папка не заменяет подключение")

        let renamed = directory.appending(path: "Renamed Workouts", directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: chosen, to: renamed)
        try check(connection.restore()?.url.path == renamed.path, "Подключение переживает переименование")
        try FileManager.default.removeItem(at: renamed)
        try fails(with: .unavailableFolder) { try connection.restore() }
    }

    private static func fixtures(at root: URL) throws {
        let journal = WorkoutJournal(root: root)
        let selected = try date("2024-02-29")
        let target = "|        | 2024-02-29 |    | - | нет | 0 | – | Чт | — | - |"
        let adjacent = "| 8 | 2024-02-28 | + | | | | | Ср | | + |"

        for id in ["2023-12-31", "2024-01-01"] {
            let row = "| 3 | \(id) | + | | | | | Ср | | |"
            try place(note(String(id.prefix(7)), rows: [row]), month: String(id.prefix(7)), at: root)
            try check(journal.snapshot(for: date(id)).draft.rating == 3, "Переход между годами")
        }

        for ending in ["\n", "\r\n"] {
            let text = note("2024-02", rows: [adjacent, target], ending: ending)
            let file = try place(text, month: "2024-02", at: root)
            let initial = try journal.snapshot(for: selected)
            try check(!initial.hasValues, "Пустые отметки")

            let external = text.replacingOccurrences(of: "| 8 |", with: "| 9 |")
            try Data(external.utf8).write(to: file)
            let update = WorkoutDraft(type: .wrestling, stretching: true, rating: 10)
            let saved = try journal.save(update, for: selected, replacing: initial)
            let expected = "| 10     | 2024-02-29 | +  |   |     | + |   | Чт |   |   |"
            try check(saved.draft == update && journal.snapshot(for: selected).draft == update, "Чтение после записи")
            try check(Data(contentsOf: file) == Data(external.replacingOccurrences(of: target, with: expected).utf8),
                      "Точечная запись с сохранением чужих изменений и окончаний строк")
            try fails(with: .conflict) { try journal.save(update, for: selected, replacing: initial) }
            try fails(with: .missingRating) {
                try journal.save(WorkoutDraft(stretching: true), for: selected, replacing: saved)
            }
            let cleared = try journal.clear(date: selected, replacing: saved)
            try check(!cleared.hasValues && !journal.snapshot(for: selected).hasValues, "Очистка")
            let clearedText = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            try check(clearedText.contains("| 2024-02-29 |") && clearedText.contains("| Чт |"), "Дата и день недели при очистке")
        }

        let historical = "| 6.5 | 2024-02-29 | | | | + | + | Чт | | |"
        let historicalText = note("2024-02", rows: [historical])
        let file = try place(historicalText, month: "2024-02", at: root)
        let incompatible = try journal.snapshot(for: selected)
        try check(incompatible.needsCorrection && incompatible.types.count == 2, "Отображение старых значений")
        try check(Data(contentsOf: file) == Data(historicalText.utf8), "Чтение сохраняет байты")

        try place(note("2024-02", rows: [target, target]), month: "2024-02", at: root)
        try fails(with: .duplicateDate("2024-02-29")) { try journal.snapshot(for: selected) }
        try place(note("2024-02", rows: [adjacent]), month: "2024-02", at: root)
        try fails(with: .missingDate("2024-02-29")) { try journal.snapshot(for: selected) }
        try place(note("2024-02", rows: [target]).replacingOccurrences(of: "Домашняя", with: "Йога"),
                  month: "2024-02", at: root)
        try fails(with: .invalidTable) { try journal.snapshot(for: selected) }
        try place(note("2024-03", rows: [target]), month: "2024-02", at: root)
        try fails(with: .invalidMonth("2024-02")) { try journal.snapshot(for: selected) }
        try FileManager.default.removeItem(at: file)
        try fails(with: .missingMonth("2024-02")) { try journal.snapshot(for: selected) }
        let otherFile = root.appending(path: "other.md")
        try Data(historicalText.utf8).write(to: otherFile)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: otherFile)
        try fails(with: .unsafePath) { try journal.snapshot(for: selected) }
        try check(Data(contentsOf: otherFile) == Data(historicalText.utf8), "Цель ссылки сохранилась")
    }

    private static func checkCopiedJournal(at root: URL, day: String) throws {
        let journal = WorkoutJournal(root: root)
        let date = try date(day)
        let file = monthFile(String(day.prefix(7)), at: root)
        let before = try Data(contentsOf: file)
        let initial = try journal.snapshot(for: date)
        let workout = WorkoutDraft(type: .wrestling, stretching: true, rating: initial.draft.rating == 8 ? 7 : 8)
        _ = try journal.save(workout, for: date, replacing: initial)
        try check(journal.snapshot(for: date).draft == workout, "Тестовая запись перечитана")
        let after = try Data(contentsOf: file)
        let oldLines = before.split(separator: 10, omittingEmptySubsequences: false)
        let newLines = after.split(separator: 10, omittingEmptySubsequences: false)
        try check(oldLines.count == newLines.count, "Количество строк осталось прежним")
        let changes = zip(oldLines, newLines).filter { $0 != $1 }
        try check(changes.count == 1, "Изменена ровно одна строка")
        try check(changes.allSatisfy { old, new in
            String(decoding: old, as: UTF8.self).hasPrefix("| \(day) |")
                && String(decoding: new, as: UTF8.self).hasPrefix("| \(day) |")
        }, "Изменена строка выбранного дня")
    }

    private static func note(_ month: String, rows: [String], ending: String = "\n") -> String {
        let header = "| " + columns.joined(separator: " | ") + " |"
        return (["---", "month: \(month)", "---", "", "Заметка [[Год]]", "", header,
                 "|" + String(repeating: " --- |", count: columns.count)]
                + rows + ["", "| Другая | Таблица |", "| --- | --- |", "| 1 | 2 |", "", "Выводы", ""])
            .joined(separator: ending)
    }

    private static func date(_ id: String) throws -> Date {
        let components = id.split(separator: "-").compactMap { Int($0) }
        guard components.count == 3, let date = WorkoutJournal.calendar.date(from: DateComponents(
            year: components[0], month: components[1], day: components[2]
        )), WorkoutJournal.dayID(date) == id else {
            throw CheckError.failure("Некорректная дата \(id)")
        }
        return date
    }

    private static func monthFile(_ month: String, at root: URL) -> URL {
        root.appending(path: "📓 Journal").appending(path: String(month.prefix(4))).appending(path: "\(month).md")
    }

    @discardableResult
    private static func place(_ text: String, month: String, at root: URL) throws -> URL {
        let file = monthFile(month, at: root)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        return file
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw CheckError.failure(message) }
    }

    private static func fails<T>(with expected: JournalError, _ operation: () throws -> T) throws {
        do {
            _ = try operation()
            throw CheckError.failure("Ожидалась ошибка: \(expected.localizedDescription)")
        } catch let error as JournalError {
            try check(error.localizedDescription == expected.localizedDescription, "Неожиданная ошибка: \(error)")
        }
    }

    private enum CheckError: Error { case failure(String) }
}

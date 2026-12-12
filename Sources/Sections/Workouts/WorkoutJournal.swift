import Foundation

enum WorkoutType: String, CaseIterable, Identifiable {
    case striking = "Ударка"
    case wrestling = "Борьба"
    case sparring = "Спарринг"
    case running = "Бег"
    case skiing = "Лыжи"
    case home = "Домашняя"

    var id: Self { self }
}

struct WorkoutDraft: Equatable {
    var type: WorkoutType?
    var stretching = false
    var rating: Int?

    var isActive: Bool { type != nil || stretching }
}

struct WorkoutSnapshot {
    let fields: [String: String]
    var isNewMonth = false

    var types: [WorkoutType] {
        WorkoutType.allCases.filter { Self.isMark(fields[$0.rawValue]) }
    }

    var draft: WorkoutDraft {
        let rating = Int(fields["Оценка"] ?? "")
        return WorkoutDraft(
            type: types.count == 1 ? types.first : nil,
            stretching: Self.isMark(fields["Растяжка"]),
            rating: rating.flatMap { (1...10).contains($0) ? $0 : nil }
        )
    }

    var hasValues: Bool { fields.values.contains(where: Self.isMark) }

    var needsCorrection: Bool {
        let isActive = !types.isEmpty || draft.stretching
        return types.count > 1 || (isActive ? draft.rating == nil : Self.isMark(fields["Оценка"]))
    }

    private static func isMark(_ value: String?) -> Bool {
        guard let value else { return false }
        return !["", "-", "—", "–", "0", "нет"].contains(value.lowercased())
    }
}

enum JournalError: LocalizedError {
    case unsafePath, unavailableFolder, unreadable, missingMonth(String), invalidMonth(String)
    case invalidTable, missingDate(String), duplicateDate(String), conflict, missingRating
    case useClear, writeFailed

    var errorDescription: String? {
        switch self {
        case .unsafePath: "Папка или заметка журнала открывается через символическую ссылку."
        case .unavailableFolder: "Выберите доступную папку Workouts, в которой есть 📓 Journal."
        case .unreadable: "Не удалось прочитать заметку в UTF-8. Проверьте доступ и формат файла."
        case .missingMonth(let month): "Заметка за \(month) исчезла из журнала. Перечитайте запись перед сохранением."
        case .invalidMonth(let month): "Свойство month в заметке должно содержать \(month)."
        case .invalidTable: "Не удалось однозначно определить таблицу тренировок или её колонки."
        case .missingDate(let day): "В таблице нет строки за \(day)."
        case .duplicateDate(let day): "В таблице несколько строк за \(day)."
        case .conflict: "Запись изменилась в файле. Перечитайте её перед повторным сохранением."
        case .missingRating: "Выберите целую оценку от 1 до 10."
        case .useClear: "Чтобы убрать всю активность, используйте «Очистить запись»."
        case .writeFailed: "Не удалось записать заметку. Проверьте доступ к журналу и повторите."
        }
    }
}

struct WorkoutJournal {
    static func folderConnection(
        defaults: UserDefaults = .standard,
        testCopy: URL? = Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: "Prototype Workouts", directoryHint: .isDirectory)
    ) -> ObsidianFolderConnection {
        ObsidianFolderConnection(
            bookmarkKey: "WorkoutJournalFolderBookmark",
            defaults: defaults,
            testCopy: testCopy,
            checkedRoot: checkedRoot,
            unavailableFolder: JournalError.unavailableFolder
        )
    }

    static var calendar: Calendar { Calendar(identifier: .gregorian) }

    static func dayID(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    let root: URL

    static func checkedRoot(_ url: URL) throws -> URL {
        let root = url.standardizedFileURL
        let journal = root.appending(path: "📓 Journal", directoryHint: .isDirectory)
        guard root.resolvingSymlinksInPath().path == root.path,
              journal.resolvingSymlinksInPath().path == journal.path else { throw JournalError.unsafePath }
        guard (try? journal.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              FileManager.default.isReadableFile(atPath: journal.path) else {
            throw JournalError.unavailableFolder
        }
        return root
    }

    func snapshot(for date: Date) throws -> WorkoutSnapshot {
        let day = Self.dayID(date)
        let file = try file(for: day)
        guard try monthExists(at: file) else {
            let fields = Dictionary(uniqueKeysWithValues: MonthNote.editableColumns.map { ($0, "") })
            return WorkoutSnapshot(fields: fields, isNewMonth: true)
        }
        return try read(file, day: day).snapshot
    }

    func save(_ draft: WorkoutDraft, for date: Date, replacing original: WorkoutSnapshot) throws -> WorkoutSnapshot {
        guard draft.isActive else { throw JournalError.useClear }
        guard let rating = draft.rating, (1...10).contains(rating) else { throw JournalError.missingRating }
        var fields = Dictionary(uniqueKeysWithValues: WorkoutType.allCases.map {
            ($0.rawValue, $0 == draft.type ? "+" : "")
        })
        fields["Растяжка"] = draft.stretching ? "+" : ""
        fields["Оценка"] = String(rating)
        return try write(fields, date: date, replacing: original, createMonth: original.isNewMonth)
    }

    func clear(date: Date, replacing original: WorkoutSnapshot) throws -> WorkoutSnapshot {
        let fields = Dictionary(uniqueKeysWithValues: MonthNote.editableColumns.map { ($0, "") })
        return try write(fields, date: date, replacing: original, createMonth: false)
    }

    private func file(for day: String) throws -> URL {
        let base = try Self.checkedRoot(root)
        let year = String(day.prefix(4))
        let month = String(day.prefix(7))
        let folder = base.appending(path: "📓 Journal").appending(path: year, directoryHint: .isDirectory)
        let file = folder.appending(path: "\(month).md", directoryHint: .notDirectory)
        guard folder.resolvingSymlinksInPath().path == folder.path,
              file.resolvingSymlinksInPath().path == file.path else { throw JournalError.unsafePath }
        if let type = try itemType(at: folder), type != .typeDirectory {
            throw JournalError.unsafePath
        }
        return file
    }

    private func itemType(at url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return nil
        } catch {
            throw JournalError.unreadable
        }
    }

    private func monthExists(at file: URL) throws -> Bool {
        guard let type = try itemType(at: file) else { return false }
        if type == .typeSymbolicLink { throw JournalError.unsafePath }
        guard type == .typeRegular else { throw JournalError.unreadable }
        return true
    }

    private func read(_ file: URL, day: String) throws -> MonthNote {
        guard let data = try? Data(contentsOf: file), let source = String(data: data, encoding: .utf8) else {
            throw JournalError.unreadable
        }
        return try MonthNote(source, day: day)
    }

    private func write(_ fields: [String: String], date: Date, replacing original: WorkoutSnapshot,
                       createMonth: Bool) throws -> WorkoutSnapshot {
        let day = Self.dayID(date)
        let file = try file(for: day)
        let folder = file.deletingLastPathComponent()
        let missing = JournalError.missingMonth(String(day.prefix(7)))
        if try !monthExists(at: file) {
            guard createMonth else { throw missing }
            if try itemType(at: folder) == nil {
                do {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    // A concurrent writer created the folder. Validate its type during coordination.
                } catch {
                    throw JournalError.writeFailed
                }
            }
        }
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<WorkoutSnapshot, Error>?
        coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { coordinatedFile in
            result = Result {
                guard try self.file(for: day).path == coordinatedFile.standardizedFileURL.path else {
                    throw JournalError.unsafePath
                }
                let exists = try monthExists(at: coordinatedFile)
                guard exists || createMonth else { throw missing }
                let current = try exists ? read(coordinatedFile, day: day) : MonthNote.newMonth(for: date, day: day)
                guard current.snapshot.fields == original.fields else { throw JournalError.conflict }
                let updated = Data(current.replacingCells(with: fields).utf8)
                do {
                    if exists {
                        try updated.write(to: coordinatedFile, options: .atomic)
                    } else {
                        try create(updated, at: coordinatedFile)
                    }
                } catch let error as CocoaError where !exists && error.code == .fileWriteFileExists {
                    throw JournalError.conflict
                } catch {
                    throw JournalError.writeFailed
                }
                return WorkoutSnapshot(fields: fields)
            }
        }
        guard let result, coordinationError == nil else { throw JournalError.writeFailed }
        return try result.get()
    }

    private func create(_ data: Data, at file: URL) throws {
        let staging = file.deletingLastPathComponent().appending(path: ".assistant-\(UUID()).tmp")
        defer { try? FileManager.default.removeItem(at: staging) }
        try data.write(to: staging, options: .withoutOverwriting)
        // Publish the complete note without replacing a file created concurrently.
        try FileManager.default.linkItem(at: staging, to: file)
    }
}

private struct MonthNote {
    static let editableColumns = WorkoutType.allCases.map(\.rawValue) + ["Растяжка", "Оценка"]
    static let requiredColumns = ["Дата", "День"] + editableColumns

    let source: String
    let cells: [String: Substring]
    let snapshot: WorkoutSnapshot

    static func newMonth(for date: Date, day: String) throws -> MonthNote {
        let calendar = WorkoutJournal.calendar
        guard let days = calendar.range(of: .day, in: .month, for: date),
              let first = calendar.dateInterval(of: .month, for: date)?.start else {
            throw JournalError.writeFailed
        }
        let month = String(day.prefix(7))
        let year = day.prefix(4)
        let title = DateFormatter()
        title.locale = Locale(identifier: "ru_RU")
        title.calendar = calendar
        title.timeZone = calendar.timeZone
        title.dateFormat = "LLLL yyyy"
        let weekdays = ["Вс", "Пн", "Вт", "Ср", "Чт", "Пт", "Сб"]
        let empty = Array(repeating: "", count: editableColumns.count)
        let rows = try days.map { number in
            guard let date = calendar.date(byAdding: .day, value: number - days.lowerBound, to: first) else {
                throw JournalError.writeFailed
            }
            let weekday = weekdays[calendar.component(.weekday, from: date) - 1]
            return tableRow([WorkoutJournal.dayID(date), weekday] + empty)
        }
        let header = [
            "---", "month: \(month)", "tags: [month]", "---", "",
            "# \(title.string(from: date).capitalized)", "", "Год: [\(year)](\(year).md)", "",
            "Отметьте тренировку и растяжку знаком `+`. Оцените тренировку от 1 до 10.", "",
            tableRow(requiredColumns), tableRow(Array(repeating: "---", count: requiredColumns.count))
        ]
        let source = (header + rows + ["", "## Заметки и выводы", ""]).joined(separator: "\n")
        return try MonthNote(source, day: day)
    }

    private static func tableRow(_ columns: [String]) -> String {
        "| " + columns.joined(separator: " | ") + " |"
    }

    init(_ source: String, day: String) throws {
        let month = String(day.prefix(7))
        let lines = Array(source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline))
        guard lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) == "---",
              let end = lines.dropFirst().firstIndex(where: { Self.trim($0) == "---" }) else {
            throw JournalError.invalidMonth(month)
        }
        let months = lines[1..<end].compactMap { line -> String? in
            guard line.hasPrefix("month:") else { return nil }
            return Self.trim(line.dropFirst("month:".count))
        }
        guard months.count == 1, [month, "\"\(month)\"", "'\(month)'"].contains(months[0]) else {
            throw JournalError.invalidMonth(month)
        }

        var table: (columns: [String], firstRow: Int)?
        var fence: (marker: Character, length: Int)?
        for index in lines.indices.dropFirst(end + 1) {
            let line = Self.trim(lines[index])
            if let open = fence {
                let markers = line.prefix(while: { $0 == open.marker })
                if markers.count >= open.length && line.dropFirst(markers.count).isEmpty { fence = nil }
                continue
            }
            if let marker = line.first, marker == "`" || marker == "~" {
                let length = line.prefix(while: { $0 == marker }).count
                if length >= 3 {
                    fence = (marker, length)
                    continue
                }
            }
            guard let header = Self.row(lines[index])?.map(Self.trim),
                  Set(Self.requiredColumns).isSubset(of: Set(header)),
                  index + 1 < lines.count,
                  let divider = Self.row(lines[index + 1])?.map(Self.trim),
                  divider.count == header.count,
                  divider.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil }) else { continue }
            guard table == nil, Set(header).count == header.count else { throw JournalError.invalidTable }
            table = (header, index + 2)
        }
        guard let table, let dateColumn = table.columns.firstIndex(of: "Дата") else { throw JournalError.invalidTable }
        var target: [String: Substring]?
        for line in lines.dropFirst(table.firstRow) {
            guard let row = Self.row(line) else {
                if Self.trim(line).hasPrefix("|") { throw JournalError.invalidTable }
                break
            }
            guard row.count == table.columns.count else { throw JournalError.invalidTable }
            if Self.trim(row[dateColumn]) == day {
                guard target == nil else { throw JournalError.duplicateDate(day) }
                target = Dictionary(uniqueKeysWithValues: zip(table.columns, row))
            }
        }
        guard let target else { throw JournalError.missingDate(day) }
        self.source = source
        cells = target
        snapshot = WorkoutSnapshot(fields: target.filter { Self.editableColumns.contains($0.key) }.mapValues(Self.trim))
    }

    func replacingCells(with fields: [String: String]) -> String {
        var output = ""
        var cursor = source.startIndex
        let edits = fields.compactMap { key, value -> (Substring, String)? in
            guard let cell = cells[key], Self.trim(cell) != value else { return nil }
            return (cell, value)
        }
        for (cell, value) in edits.sorted(by: { $0.0.startIndex < $1.0.startIndex }) {
            output += source[cursor..<cell.startIndex]
            output += Self.format(cell, value: value)
            cursor = cell.endIndex
        }
        output += source[cursor...]
        return output
    }

    private static func format(_ cell: Substring, value: String) -> String {
        if value.isEmpty {
            return cell.map { $0.isWhitespace ? String($0) : " " }.joined()
        }
        if trim(cell).isEmpty {
            return " " + value + String(repeating: " ", count: max(1, cell.count - value.count - 1))
        }
        let prefix = cell.prefix(while: \.isWhitespace)
        let suffix = cell.reversed().prefix(while: \.isWhitespace).reversed()
        return String(prefix) + value + String(suffix)
    }

    private static func trim(_ cell: Substring) -> String {
        cell.trimmingCharacters(in: .whitespaces)
    }

    private static func row(_ line: Substring) -> [Substring]? {
        guard let start = line.firstIndex(where: { !$0.isWhitespace }),
              let end = line.lastIndex(where: { !$0.isWhitespace }),
              line[start] == "|", line[end] == "|", start < end else { return nil }
        return line[line.index(after: start)..<end].split(separator: "|", omittingEmptySubsequences: false)
    }
}

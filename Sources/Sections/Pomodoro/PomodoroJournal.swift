import Foundation

struct PomodoroJournal {
    private static let writeLock = NSLock()
    let root: URL

    static func folderConnection(defaults: UserDefaults = .standard) -> ObsidianFolderConnection {
        ObsidianFolderConnection(bookmarkKey: "PomodoroJournalFolderBookmark",
                                 defaults: defaults, testCopy: nil,
                                 checkedRoot: checkedRoot, unavailableFolder: PomodoroError.unavailableFolder)
    }

    static func deliver(_ records: [PomodoroRecord]) -> (delivered: Set<UUID>, failure: String?) {
        var delivered: Set<UUID> = []
        var failure: String?
        for record in records {
            guard let bookmark = record.destination else { continue }
            do {
                let root: URL
                do {
                    root = try ObsidianFolderConnection.resolve(bookmark)
                } catch {
                    throw PomodoroError.unavailableFolder
                }
                try PomodoroJournal(root: root).append(record)
                delivered.insert(record.id)
            } catch {
                failure = error.localizedDescription
            }
        }
        return (delivered, failure)
    }

    static func checkedRoot(_ url: URL) throws -> URL {
        let root = url.standardizedFileURL
        guard root.isFileURL, root.resolvingSymlinksInPath().path == root.path else {
            throw PomodoroError.unsafePath
        }
        guard (try? itemType(root)) == .typeDirectory else { throw PomodoroError.unavailableFolder }
        return root
    }

    func append(_ record: PomodoroRecord) throws {
        let day = record.start.day
        guard day.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2}$", options: .regularExpression) != nil else {
            throw PomodoroError.invalidDate
        }
        let base = try Self.checkedRoot(root)
        let year = base.appending(path: String(day.prefix(4)), directoryHint: .isDirectory)
        let file = year.appending(path: "\(day.prefix(7)).md", directoryHint: .notDirectory)
        Self.writeLock.lock()
        defer { Self.writeLock.unlock() }

        for _ in 0..<3 {
            _ = try Self.checkedRoot(base)
            let original = try read(file, year: year)
            let source = try original.map { data in
                guard let content = String(data: data, encoding: .utf8) else {
                    throw PomodoroError.invalidTable(day)
                }
                return content
            } ?? Self.monthTitle(for: day)
            guard let updated = try PomodoroMonth(source: source).appending(record) else { return }
            if try Self.itemType(year) == nil {
                do {
                    try FileManager.default.createDirectory(at: year, withIntermediateDirectories: false)
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    continue
                }
            }
            // Obsidian and sync clients can also write to this file.
            _ = try Self.checkedRoot(base)
            guard try read(file, year: year) == original else { continue }
            try Data(updated.utf8).write(to: file, options: .atomic)
            return
        }
        throw PomodoroError.conflict
    }

    private func read(_ file: URL, year: URL) throws -> Data? {
        if let type = try Self.itemType(year), type != .typeDirectory {
            throw PomodoroError.unsafePath
        }
        guard let type = try Self.itemType(file) else { return nil }
        guard type == .typeRegular else { throw PomodoroError.unsafePath }
        return try Data(contentsOf: file)
    }

    private static func itemType(_ url: URL) throws -> FileAttributeType? {
        do {
            return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return nil
        }
    }

    private static func monthTitle(for day: String) -> String {
        let months = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
                      "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
        let month = Int(day.dropFirst(5).prefix(2)) ?? 0
        let year = day.prefix(4)
        let title = (1...12).contains(month) ? "\(months[month - 1]) \(year)" : String(day.prefix(7))
        return "# \(title)\n"
    }
}

private struct PomodoroMonth {
    let source: String

    func appending(_ record: PomodoroRecord) throws -> String? {
        let marker = "<!-- pomodoro:\(record.id.uuidString) -->"
        let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let newline = source.first(where: \.isNewline).map(String.init) ?? "\n"
        let day = record.start.day
        let heading = "## \(day)"
        let header = "| Начало | Время фокуса | Статус | Задача |"
        let divider = "| --- | ---: | --- | --- |"
        let row = "| \(record.start.time) | \(PomodoroState.displayTime(record.seconds)) | \(record.status.rawValue) | \(Self.escape(record.task)) \(marker) |"

        let visible = try contentLines(lines, day: day)
        if visible.contains(where: { Self.trim(lines[$0]).hasSuffix("\(marker) |") }) { return nil }
        let headings = visible.filter { Self.trim(lines[$0]).hasPrefix("## ") || Self.trim(lines[$0]).hasPrefix("# ") }
        let matches = headings.filter { Self.trim(lines[$0]) == heading }
        guard matches.count <= 1 else { throw PomodoroError.duplicateDay(day) }
        guard let start = matches.first else {
            let spacing = source.isEmpty ? "" : source.hasSuffix(newline) ? newline : newline + newline
            return source + spacing + [heading, "", header, divider, row, ""].joined(separator: newline)
        }

        let end = headings.first { $0 > start } ?? lines.endIndex
        let tableLines = visible.filter { $0 > start && $0 < end && Self.trim(lines[$0]).hasPrefix("|") }
        guard let first = tableLines.first, let last = tableLines.last, last > first,
              tableLines.count == last - first + 1,
              Self.cells(lines[first]) == Self.cells(Substring(header)),
              let separators = Self.cells(lines[first + 1]), separators.count == 4,
              separators.allSatisfy({ $0.range(of: "^:?-+:?$", options: .regularExpression) != nil }),
              tableLines.dropFirst(2).allSatisfy({ Self.cells(lines[$0])?.count == 4 }) else {
            throw PomodoroError.invalidTable(day)
        }
        var updated = source
        // Insert before the original line ending to retain all existing bytes.
        updated.insert(contentsOf: newline + row, at: lines[last].endIndex)
        return updated
    }

    private func contentLines(_ lines: [Substring], day: String) throws -> [Int] {
        var start = 0
        if lines.first?.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")) == "---" {
            guard let end = lines.indices.dropFirst().first(where: { Self.trim(lines[$0]) == "---" }) else {
                throw PomodoroError.invalidTable(day)
            }
            start = end + 1
        }
        var visible: [Int] = []
        var fence: (marker: Character, count: Int)?
        for index in lines.indices.dropFirst(start) {
            let line = Self.trim(lines[index])
            if let open = fence {
                let prefix = line.prefix(while: { $0 == open.marker })
                if prefix.count >= open.count && prefix.count == line.count { fence = nil }
            } else if let marker = line.first, marker == "`" || marker == "~",
                      case let count = line.prefix(while: { $0 == marker }).count, count >= 3 {
                fence = (marker, count)
            } else {
                visible.append(index)
            }
        }
        guard fence == nil else { throw PomodoroError.invalidTable(day) }
        return visible
    }

    private static func cells(_ source: Substring) -> [String]? {
        let line = trim(source)
        guard line.first == "|", line.last == "|" else { return nil }
        var fields: [String] = []
        var field = ""
        var escaped = false
        for character in line.dropFirst().dropLast() {
            if character == "|" && !escaped {
                fields.append(trim(field))
                field = ""
            } else {
                field.append(character)
            }
            escaped = character == "\\" && !escaped
        }
        fields.append(trim(field))
        return fields
    }

    private static func trim(_ line: some StringProtocol) -> String {
        line.trimmingCharacters(in: .whitespaces)
    }

    private static func escape(_ task: String) -> String {
        task.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .map { character in
                guard "|\\`*_{}[]<>&~!=#$^%".contains(character),
                      let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
                    return String(character)
                }
                return "&#\(scalar.value);"
            }.joined()
    }
}

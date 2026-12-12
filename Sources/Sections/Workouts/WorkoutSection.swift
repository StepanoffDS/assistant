import AppKit
import SwiftUI

@MainActor
final class WorkoutSection: AssistantSection {
    let id = "workouts"
    let title = "Тренировки"
    let symbol = "dumbbell.fill"

    private let form: WorkoutForm

    init(connection: ObsidianFolderConnection) {
        form = WorkoutForm(connection: connection)
    }

    var unsavedChanges: String? {
        form.isDirty ? "Запись за \(WorkoutJournal.dayID(form.date))." : nil
    }

    func open() { form.open() }
    func dismissTransientUI() { form.showsCalendar = false }
    func discard() { form.discard() }
    func save() -> Bool { form.save() }

    func makeView(actions: SectionActions) -> AnyView {
        AnyView(WorkoutFormView(
            form: form,
            title: title,
            symbol: symbol,
            onDate: { date in
                let calendar = WorkoutJournal.calendar
                let day = calendar.startOfDay(for: date)
                guard day != self.form.date, day <= calendar.startOfDay(for: .now) else { return }
                actions.confirmDeparture("открыть другую дату") { proceed in
                    if proceed { self.form.load(day) }
                }
            },
            onReload: {
                actions.confirmDeparture("перечитать запись") { proceed in
                    if proceed { self.form.load(self.form.date) }
                }
            },
            onClear: { self.confirmClear(actions: actions) },
            onChooseFolder: { self.chooseFolder(actions: actions) }
        ))
    }

    private func chooseFolder(actions: SectionActions) {
        let picker = NSOpenPanel()
        picker.title = "Подключить журнал Obsidian"
        picker.message = "Выберите папку проекта, в которой находится 📓 Journal."
        picker.prompt = "Подключить"
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = false
        picker.directoryURL = form.location?.isTestCopy == false ? form.location?.url : nil
        actions.chooseFolder(picker) { url in
            actions.confirmDeparture("сменить папку журнала") { proceed in
                if proceed { self.form.connect(url) }
            }
        }
    }

    private func confirmClear(actions: SectionActions) {
        let alert = NSAlert()
        alert.messageText = "Очистить запись за \(WorkoutJournal.dayID(form.date))?"
        alert.informativeText = "Тренировка, растяжка и оценка будут удалены из этой записи."
        alert.addButton(withTitle: "Отмена").keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: "Очистить").hasDestructiveAction = true
        actions.presentAlert(alert) { response in
            if response == .alertSecondButtonReturn { self.form.clear() }
        }
    }
}

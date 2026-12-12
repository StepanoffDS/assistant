import AppKit
import SwiftUI

@MainActor
protocol AssistantSection {
    var id: String { get }
    var title: String { get }
    var symbol: String { get }
    var unsavedChanges: String? { get }

    func open()
    func dismissTransientUI()
    func discard()
    func save() -> Bool
    func makeView(actions: SectionActions) -> AnyView
}

@MainActor
struct SectionActions {
    let confirmDeparture: (String, @escaping (Bool) -> Void) -> Void
    let presentAlert: (NSAlert, @escaping (NSApplication.ModalResponse) -> Void) -> Void
    let chooseFolder: (NSOpenPanel, @escaping (URL) -> Void) -> Void
}

struct SectionOption: Identifiable {
    let id: String
    let title: String
    let symbol: String
}

struct SectionHostView: View {
    let options: [SectionOption]
    let selectedID: String
    let content: AnyView
    let isPanel: Bool
    let onSelect: (String) -> Void
    let onTransfer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Раздел")
                    .foregroundStyle(.secondary)
                Menu {
                    ForEach(options) { option in
                        Button {
                            onSelect(option.id)
                        } label: {
                            Label(option.id == selectedID ? "\(option.title) ✓" : option.title,
                                  systemImage: option.symbol)
                                .labelStyle(.titleAndIcon)
                        }
                        .accessibilityLabel(option.title)
                        .accessibilityAddTraits(option.id == selectedID ? .isSelected : [])
                    }
                } label: {
                    if let selected = options.first(where: { $0.id == selectedID }) {
                        Label(selected.title, systemImage: selected.symbol)
                            .labelStyle(.titleAndIcon)
                    } else {
                        Text("Разделы")
                    }
                }
            }
            content.id(selectedID)
            Divider()
            HStack {
                Button(action: onTransfer) {
                    Label(isPanel ? "Открыть в отдельном окне" : "Вернуться в панель",
                          systemImage: isPanel ? "macwindow" : "menubar.rectangle")
                }
                Spacer()
                Button("Выйти") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
            .buttonStyle(.borderless)
        }
        .padding(20)
        .frame(width: 408)
        .fixedSize(horizontal: false, vertical: true)
    }
}

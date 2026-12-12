import AppKit
import Combine
import SwiftUI

@main
struct Assistant {
    @MainActor static func main() {
        let application = NSApplication.shared
        let pomodoro = PomodoroSection()
        let controller = AssistantController(sections: [
            WorkoutSection(connection: WorkoutJournal.folderConnection()),
            pomodoro
        ], pomodoro: pomodoro)
        application.delegate = controller
        application.run()
        withExtendedLifetime(controller) {}
    }
}

@MainActor
final class AssistantController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let windowBounds = NSRect(x: 0, y: 0, width: 408, height: 370)
    private let windowStyle: NSWindow.StyleMask = [.titled, .closable]
    private let sections: [any AssistantSection]
    private let pomodoro: PomodoroSection
    private var sectionIndex: Int
    private var section: any AssistantSection { sections[sectionIndex] }
    private var statusItem: NSStatusItem?
    private var statusObservation: AnyCancellable?
    private var panel: NSPanel?
    private var window: NSWindow?
    private var activeWindow: NSWindow?
    private var isConfirming = false
    private var outsideMonitor: Any?
    private var outsideCheck: Task<Void, Never>?

    init(sections: [any AssistantSection], pomodoro: PomodoroSection) {
        precondition(Set(sections.map(\.id)).count == sections.count)
        guard let sectionIndex = sections.firstIndex(where: { $0.id == pomodoro.id }) else {
            preconditionFailure("The initial section must be registered.")
        }
        self.sections = sections
        self.pomodoro = pomodoro
        self.sectionIndex = sectionIndex
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.imagePosition = .imageLeading
            button.target = self
            button.action = #selector(togglePanel)
        }
        statusItem = item
        statusObservation = pomodoro.$state.combineLatest(pomodoro.$now)
            .map { state, now in state.menuBarTimer(at: now) }
            .removeDuplicates()
            .sink { [weak self] timer in self?.updateStatusItem(timer) }
        outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            self?.scheduleOutsideClose()
        }
    }

    private func updateStatusItem(_ timer: PomodoroMenuBarTimer?) {
        guard let item = statusItem, let button = item.button else { return }
        guard let timer else {
            button.title = ""
            button.image = NSImage(systemSymbolName: "star.circle.fill", accessibilityDescription: nil)
            button.toolTip = "Assistant"
            button.setAccessibilityLabel("Assistant")
            item.length = NSStatusItem.squareLength
            return
        }

        let isBreak = timer.kind == .rest
        let phase = isBreak ? "Перерыв" : "Фокус"
        let color: NSColor = isBreak ? .systemGreen : .systemRed
        let symbol = NSImage(systemSymbolName: isBreak ? "cup.and.saucer.fill" : "timer",
                             accessibilityDescription: nil)
        let image = symbol?.withSymbolConfiguration(.init(paletteColors: [color]))
        image?.isTemplate = false
        button.image = image ?? symbol
        button.title = "\(timer.minutes) мин"
        let description = "Assistant — \(phase), осталось \(button.title)"
        button.toolTip = description
        button.setAccessibilityLabel(description)
        item.length = NSStatusItem.variableLength
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let outsideMonitor { NSEvent.removeMonitor(outsideMonitor) }
        outsideCheck?.cancel()
    }

    func applicationDidResignActive(_ notification: Notification) {
        scheduleOutsideClose()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !isConfirming else { return .terminateCancel }
        guard section.unsavedChanges != nil, let host = activeWindow else { return .terminateNow }
        // Reply after AppKit has entered its deferred termination loop.
        DispatchQueue.main.async {
            self.confirmDeparture(from: host, action: "выйти из Assistant") { proceed in
                sender.reply(toApplicationShouldTerminate: proceed)
            }
        }
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if sender === activeWindow { requestClose() }
        return false
    }

    @objc private func togglePanel() {
        if activeWindow === panel, activeWindow != nil {
            requestClose()
        } else if let window = activeWindow {
            bringForward(window)
        } else {
            section.open()
            show(isPanel: true)
        }
    }

    private func show(isPanel: Bool) {
        cancelOutsideClose()
        section.dismissTransientUI()
        let destination: NSWindow
        if isPanel {
            let host = panel ?? makePanel()
            panel = host
            destination = host
        } else {
            let host = window ?? makeWindow()
            window = host
            destination = host
        }
        installContent(in: destination, isPanel: isPanel)
        if let panel = destination as? NSPanel { position(panel) }
        let previous = activeWindow
        activeWindow = destination
        previous?.orderOut(nil)
        bringForward(destination)
    }

    private func makePanel() -> NSPanel {
        let host = NSPanel(contentRect: windowBounds, styleMask: windowStyle, backing: .buffered, defer: false)
        host.isFloatingPanel = true
        host.hidesOnDeactivate = false
        host.becomesKeyOnlyIfNeeded = false
        host.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        configure(host)
        return host
    }

    private func makeWindow() -> NSWindow {
        let host = NSWindow(contentRect: windowBounds, styleMask: windowStyle, backing: .buffered, defer: false)
        configure(host)
        host.center()
        return host
    }

    private func configure(_ host: NSWindow) {
        host.title = "Assistant"
        host.isReleasedWhenClosed = false
        host.delegate = self
    }

    private func installContent(in host: NSWindow, isPanel: Bool) {
        let actions = SectionActions(
            confirmDeparture: { [weak self, weak host] action, completion in
                guard let self, let host else { return }
                self.confirmDeparture(from: host, action: action, completion: completion)
            },
            presentAlert: { [weak self, weak host] alert, completion in
                guard let self, let host, !self.isConfirming else { return }
                self.present(alert, from: host, completion: completion)
            },
            chooseFolder: { [weak self, weak host] picker, completion in
                guard let self, let host else { return }
                self.chooseFolder(picker, from: host, completion: completion)
            }
        )
        host.contentViewController = NSHostingController(rootView: SectionHostView(
            options: sections.map { SectionOption(id: $0.id, title: $0.title, symbol: $0.symbol) },
            selectedID: section.id,
            content: section.makeView(actions: actions),
            isPanel: isPanel,
            onSelect: { [weak self] in self?.selectSection($0) },
            onTransfer: { [weak self] in self?.show(isPanel: !isPanel) }
        ))
    }

    private func selectSection(_ id: String) {
        guard let index = sections.firstIndex(where: { $0.id == id }),
              index != sectionIndex, let host = activeWindow else { return }
        section.dismissTransientUI()
        confirmDeparture(from: host, action: "открыть другой раздел") { [weak self] proceed in
            guard let self, proceed else { return }
            section.discard()
            sectionIndex = index
            section.open()
            installContent(in: host, isPanel: host === panel)
            if let panel = host as? NSPanel { position(panel) }
        }
    }

    private func position(_ panel: NSPanel) {
        guard let button = statusItem?.button, let anchor = button.window else { return }
        let rect = anchor.convertToScreen(button.convert(button.bounds, to: nil))
        guard let screen = anchor.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(rect) }) else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        let x = min(max(rect.midX - frame.width / 2, visible.minX), visible.maxX - frame.width)
        let top = min(rect.minY - 5, visible.maxY)
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
    }

    private func bringForward(_ host: NSWindow) {
        NSApp.activate()
        host.makeKeyAndOrderFront(nil)
    }

    private func scheduleOutsideClose() {
        guard let host = activeWindow, host === panel, !isConfirming, outsideCheck == nil else { return }
        // Let the system deliver the activating click before presenting a sheet.
        outsideCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self else { return }
            outsideCheck = nil
            requestClose()
        }
    }

    private func cancelOutsideClose() {
        outsideCheck?.cancel()
        outsideCheck = nil
    }

    private func requestClose() {
        cancelOutsideClose()
        guard let host = activeWindow else { return }
        section.dismissTransientUI()
        confirmDeparture(from: host, action: "закрыть раздел") { [weak self] proceed in
            guard proceed else { return }
            self?.section.discard()
            self?.activeWindow = nil
            host.orderOut(nil)
        }
    }

    private func chooseFolder(_ picker: NSOpenPanel, from host: NSWindow, completion: @escaping (URL) -> Void) {
        guard !isConfirming else { return }
        isConfirming = true
        cancelOutsideClose()
        picker.beginSheetModal(for: host) { [weak self] response in
            guard let self else { return }
            isConfirming = false
            if response == .OK, let url = picker.url { completion(url) }
        }
    }

    private func confirmDeparture(from host: NSWindow, action: String, completion: @escaping (Bool) -> Void) {
        guard !isConfirming else {
            completion(false)
            return
        }
        guard let changes = section.unsavedChanges else {
            completion(true)
            return
        }
        let alert = NSAlert()
        alert.messageText = "Сохранить изменения?"
        alert.informativeText = "Чтобы \(action), выберите, что сделать с правками. \(changes)"
        alert.addButton(withTitle: "Сохранить")
        alert.addButton(withTitle: "Не сохранять").hasDestructiveAction = true
        alert.addButton(withTitle: "Остаться").keyEquivalent = "\u{1B}"
        present(alert, from: host) { [weak self] response in
            guard let self else {
                completion(false)
                return
            }
            switch response {
            case .alertFirstButtonReturn:
                completion(section.save())
            case .alertSecondButtonReturn:
                completion(true)
            default:
                completion(false)
            }
        }
    }

    private func present(_ alert: NSAlert, from host: NSWindow, completion: @escaping (NSApplication.ModalResponse) -> Void) {
        isConfirming = true
        cancelOutsideClose()
        bringForward(host)
        alert.beginSheetModal(for: host) { [weak self] response in
            self?.isConfirming = false
            completion(response)
        }
    }
}

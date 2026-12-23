import AppKit
import AVFoundation
import Combine
import SwiftUI

enum SettingsPage: String, CaseIterable {
    case general = "General"
    case dictation = "Dictation"
    case vocabulary = "Vocabulary"
    case privacy = "Privacy"

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .dictation: return "waveform"
        case .vocabulary: return "character.book.closed"
        case .privacy: return "hand.raised"
        }
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var onApply: ((Config) -> Void)?
    var onRetry: (() -> Void)? {
        didSet { model.onRetry = onRetry }
    }
    private let model: SettingsModel

    init(config: Config, status: EngineStatus, initialPage: String? = nil) {
        model = SettingsModel(config: config, status: status)
        if let initialPage, let page = SettingsPage(rawValue: initialPage) {
            model.page = page
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 754, height: 556),
                              styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Lowkey Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        super.init(window: window)
        window.delegate = self
        let host = NSHostingController(rootView: SettingsView(model: model))
        host.sizingOptions = []
        window.contentViewController = host
        window.contentMinSize = NSSize(width: 680, height: 420)
        window.setContentSize(NSSize(width: 754, height: 556))
        window.center()
        window.setFrameAutosaveName("LowkeySettingsSidebar")
        model.onApply = { [weak self] next in self?.onApply?(next) }
        #if DEBUG
        model.applyDemo()
        if ProcessInfo.processInfo.environment["LOWKEY_SETTINGS_DEMO"]?.contains("cycle") == true {
            Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let pages = SettingsPage.allCases
                    self.select(page: pages[((pages.firstIndex(of: self.model.page) ?? 0) + 1) % pages.count].rawValue)
                }
            }
        }
        #endif
    }

    required init?(coder: NSCoder) { nil }

    func update(config: Config) { model.sync(config) }
    func showPreferencesError(_ message: String?) { model.preferencesError = message }

    func refreshStatus(_ status: EngineStatus) {
        model.setStatus(status)
        model.refreshPermissions()
    }

    func select(page: String) {
        guard let page = SettingsPage(rawValue: page) else { return }
        model.page = page
        model.refreshPermissions()
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        model.refreshDevices()
        model.refreshHistory()
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refreshPermissions()
    }

}

@MainActor
final class SettingsModel: ObservableObject {
    @Published var config: Config {
        didSet { if config != oldValue && !syncing { onApply?(config) } }
    }
    @Published var page = SettingsPage.general
    @Published var confirmingClear = false
    @Published private(set) var status: EngineStatus
    @Published private(set) var microphoneAllowed = false
    @Published private(set) var accessibilityAllowed = false
    @Published private(set) var devices: [AVCaptureDevice] = []
    @Published private(set) var historyCount = 0
    @Published private(set) var pendingRecordingCount = 0
    @Published private(set) var historyError: String?
    @Published var preferencesError: String?
    var onRetry: (() -> Void)?
    var onApply: ((Config) -> Void)?
    private var syncing = false
    private var historyObserver: UUID?
    private var deviceObservers: [NSObjectProtocol] = []

    init(config: Config, status: EngineStatus) {
        self.config = config
        self.status = status
        refreshPermissions()
        refreshDevices()
        historyObserver = HistoryStore.shared.observe { [weak self] in
            self?.refreshHistory()
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            deviceObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshDevices() }
            })
        }
    }

    deinit {
        if let historyObserver { HistoryStore.shared.stopObserving(historyObserver) }
        for observer in deviceObservers { NotificationCenter.default.removeObserver(observer) }
    }

    // External changes arrive here and must not echo back through onApply.
    func sync(_ next: Config) {
        guard next != config else { return }
        syncing = true
        config = next
        syncing = false
    }

    func setStatus(_ next: EngineStatus) {
        #if DEBUG
        if demoStatus != nil { return }
        #endif
        if status != next { status = next }
    }

    var showInDock: Bool {
        get { !config.hideFromDock }
        set { config.hideFromDock = !newValue }
    }

    var engine: TranscriptionEngineKind {
        get { config.engine }
        set {
            var next = config
            next.engine = newValue
            // Parakeet is English only, so never leave an invalid pair behind.
            if newValue == .parakeet { next.language = "en" }
            config = next
        }
    }

    func refreshPermissions() {
        let microphone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        let accessibility = PasteService.isTrusted()
        if microphone != microphoneAllowed { microphoneAllowed = microphone }
        if accessibility != accessibilityAllowed { accessibilityAllowed = accessibility }
    }

    func refreshDevices() {
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
        if found.map(\.uniqueID) != devices.map(\.uniqueID) { devices = found }
    }

    func requestMicrophone() {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                DispatchQueue.main.async { self?.refreshPermissions() }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestAccessibility() {
        PasteService.promptAccessibilityIfNeeded()
        PasteService.openAccessibilitySettings()
    }

    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func chooseModel() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Whisper model"
        panel.message = "Choose a whisper.cpp GGML model (.bin). Use a multilingual model for languages other than English."
        panel.prompt = "Choose"
        panel.allowedContentTypes = [.data]
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: config.modelPath).deletingLastPathComponent()
        if panel.runModal() == .OK, let url = panel.url { config.modelPath = url.path }
    }

    func refreshHistory() {
        let store = HistoryStore.shared
        historyCount = store.items.count
        pendingRecordingCount = store.pendingRecordingCount
        historyError = store.lastError
    }

    func clearHistory() {
        HistoryStore.shared.clearAll()
        refreshHistory()
    }

    #if DEBUG
    private var demoStatus: EngineStatus?

    // Dev-only: LOWKEY_SETTINGS_DEMO=whisper,fn,command,preparing,downloading,failed,ready,clear,cycle
    // stages Settings states for screenshots without saving config or touching the engine.
    func applyDemo() {
        guard let raw = ProcessInfo.processInfo.environment["LOWKEY_SETTINGS_DEMO"] else { return }
        let flags = Set(raw.split(separator: ",").map(String.init))
        var next = config
        if flags.contains("whisper") { next.engine = .whisper }
        if flags.contains("fn") { next.hotkey = .function }
        if flags.contains("command") { next.hotkey = .rightCommand }
        sync(next)
        confirmingClear = flags.contains("clear")
        if flags.contains("preparing") { demoStatus = .preparing }
        if flags.contains("downloading") { demoStatus = .downloading }
        if flags.contains("ready") { demoStatus = .ready }
        if flags.contains("failed") {
            demoStatus = .failed("Whisper model not found at /Users/example/Library/Application Support/Lowkey/models/ggml-small.en-q5_1.bin")
        }
        if let demoStatus { status = demoStatus }
    }
    #endif
}

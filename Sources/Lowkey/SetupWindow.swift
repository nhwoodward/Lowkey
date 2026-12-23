import AppKit
import AVFoundation
import SwiftUI

// First-run checklist: the two permissions dictation needs and the speech
// model, with live status so nothing has to be relaunched.
final class SetupWindowController: NSWindowController, NSWindowDelegate {
    var onDone: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    private let model: SetupModel

    init(hotkeyTitle: String, status: EngineStatus) {
        model = SetupModel(hotkeyTitle: hotkeyTitle, status: status)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Set Up Lowkey"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        model.onDone = { [weak self] in self?.close() }
        model.onOpenSettings = { [weak self] in self?.onOpenSettings?() }
        let host = NSHostingController(rootView: SetupView(model: model))
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.setContentSize(host.view.fittingSize)
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    func refresh(status: EngineStatus) {
        if model.status != status { model.status = status }
        model.refreshPermissions()
    }

    func setHotkeyTitle(_ title: String) {
        model.hotkeyTitle = title
    }

    // Closing is a choice too; the menu bar keeps offering setup until it is done.
    func windowWillClose(_ notification: Notification) {
        onDone?()
    }
}

private final class SetupModel: ObservableObject {
    @Published var hotkeyTitle: String
    @Published var status: EngineStatus
    @Published var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @Published var trusted = PasteService.isTrusted()
    var onDone: (() -> Void)?
    var onOpenSettings: (() -> Void)?

    init(hotkeyTitle: String, status: EngineStatus) {
        self.hotkeyTitle = hotkeyTitle
        self.status = status
    }

    var complete: Bool { microphone == .authorized && trusted && status == .ready }

    func refreshPermissions() {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let isTrusted = PasteService.isTrusted()
        if isTrusted != trusted { trusted = isTrusted }
    }

    func allowMicrophone() {
        if microphone == .notDetermined {
            AVCaptureDevice.requestAccess(for: .audio) { _ in
                DispatchQueue.main.async { self.refreshPermissions() }
            }
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    func allowAccessibility() {
        PasteService.promptAccessibilityIfNeeded()
        PasteService.openAccessibilitySettings()
    }
}

private struct SetupView: View {
    @ObservedObject var model: SetupModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                SetupRow(symbol: "mic.fill", title: "Microphone",
                         detail: "Records your voice while you dictate.") {
                    if model.microphone == .authorized {
                        Allowed()
                    } else {
                        Button("Allow…", action: model.allowMicrophone)
                            .accessibilityLabel("Allow Microphone")
                    }
                }
                SetupRow(symbol: "accessibility", title: "Accessibility",
                         detail: model.trusted
                             ? "Enables the shortcut and automatic paste."
                             : "Turn on Lowkey to use the shortcut and paste into other apps.") {
                    if model.trusted {
                        Allowed()
                    } else {
                        Button("Allow…", action: model.allowAccessibility)
                            .accessibilityLabel("Allow Accessibility")
                    }
                }
                SetupRow(symbol: "waveform", title: "Speech model", detail: modelDetail) {
                    modelStatus
                }
            } header: {
                VStack(spacing: 8) {
                    WelcomeWaveform(showsAppIcon: true)
                    Text(model.complete ? "You’re ready to dictate" : "Set Up Lowkey")
                        .font(.title.weight(.bold))
                        .foregroundStyle(.primary)
                        .contentTransition(.opacity)
                    Text("Hold **\(model.hotkeyTitle)** to speak. Release to paste.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 14)
            } footer: {
                HStack {
                    Label("Your audio stays on this Mac.", systemImage: "lock.fill")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 12)
                    Button(model.complete ? "Done" : "Finish Later") { model.onDone?() }
                        .controlSize(.large)
                        .keyboardShortcut(.defaultAction)
                        .help(model.complete ? "Close Setup" : "Resume setup from the Lowkey menu bar icon")
                }
                .padding(.top, 12)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.complete)
        // AppDelegate already checks for outstanding permissions. Refresh
        // immediately on returning from System Settings, without a second timer.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
    }

    private var modelDetail: String {
        switch model.status {
        case .ready: return "Transcribes speech offline."
        case .preparing: return "Loading the speech model…"
        case .downloading: return "Downloading about 500 MB for offline use…"
        case .failed(let message): return message
        }
    }

    @ViewBuilder private var modelStatus: some View {
        switch model.status {
        case .ready:
            Allowed(title: "Ready")
        case .preparing, .downloading:
            ProgressView()
                .controlSize(.small)
                .accessibilityLabel(model.status.summary)
        case .failed:
            Button("Settings…") { model.onOpenSettings?() }
                .accessibilityLabel("Open Dictation Settings")
        }
    }
}

private struct SetupRow<Trailing: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 32, height: 32)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(detail)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            trailing
        }
        .frame(minHeight: 49)
        .padding(.horizontal, 4)
        .accessibilityElement(children: .contain)
    }
}

private struct Allowed: View {
    var title = "Allowed"

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(title)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Namespace private var sidebarSelection

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(model.page.rawValue)
                    .font(.title.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 26)
                    .padding(.top, 28)
                if let error = model.preferencesError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 24)
                        .padding(.top, 10)
                }
                Group {
                    switch model.page {
                    case .general: GeneralSettings(model: model)
                    case .dictation: DictationSettings(model: model)
                    case .vocabulary: VocabularySettings()
                    case .privacy: PrivacySettings(model: model)
                    }
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 40, height: 40)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Lowkey").font(.headline)
                    if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        Text("Version \(version)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 44)
            VStack(spacing: 3) {
                ForEach(SettingsPage.allCases, id: \.self) { page in
                    let selected = model.page == page
                    Button { model.page = page } label: {
                        HStack(spacing: 9) {
                            Image(systemName: page.symbol)
                                .frame(width: 20)
                                .foregroundStyle(Color.accentColor)
                            Text(page.rawValue).fontWeight(selected ? .semibold : .regular)
                        }
                        .padding(.horizontal, 11)
                        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.14))
                                    .matchedGeometryEffect(id: "page", in: sidebarSelection)
                                    .transition(.identity)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.page)
            .padding(.horizontal, 10)
            Spacer(minLength: 12)
            Button {
                model.page = .dictation
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "waveform")
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.config.engine == .parakeet ? "Parakeet" : "Whisper")
                            .font(.callout.weight(.medium))
                        HStack(spacing: 5) {
                            switch model.status {
                            case .ready:
                                Circle().fill(.green).frame(width: 6, height: 6)
                                Text("Ready")
                            case .failed:
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                                Text("Needs attention")
                            case .preparing: Text("Loading…")
                            case .downloading: Text("Downloading…")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Open dictation settings")
            .padding(.horizontal, 22)
            .padding(.bottom, 20)
        }
        .frame(width: 184)
        .background(.regularMaterial)
    }
}

private struct GeneralSettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $model.config.startAtLogin) { Label("Open at login", systemImage: "power") }
                Toggle(isOn: $model.showInDock) { Label("Show Lowkey in the Dock", systemImage: "dock.rectangle") }
            } header: { Text("Startup") }

            Section {
                Toggle(isOn: $model.config.playSounds) { Label("Play start and stop sounds", systemImage: "speaker.wave.2") }
                Toggle(isOn: $model.config.showBarAlways) { Label("Show microphone when idle", systemImage: "mic") }
                Toggle(isOn: $model.config.autoPauseAudio) { Label("Pause music while dictating", systemImage: "pause.circle") }
            } header: { Text("Feedback") }

            Section {
                LabeledContent("Hold to talk") {
                    Button { model.page = .dictation } label: {
                        HStack(spacing: 6) {
                            Image(systemName: model.config.hotkey.symbol)
                            Text(model.config.hotkey.title)
                        }
                    }
                    .help("Change your dictation shortcut")
                }
                LabeledContent("Hands-free") { Text("Double-tap, then press once to finish") }
                LabeledContent("Discard recording") { Text("Esc") }
            } header: { Text("Shortcuts") }
        }
    }
}

private extension DictationHotkey {
    var symbol: String {
        switch self {
        case .rightCommand, .leftCommand: return "command"
        case .rightOption: return "option"
        case .function: return "globe"
        }
    }
}

private struct DictationSettings: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                Picker("Hold to talk", selection: $model.config.hotkey) {
                    ForEach(DictationHotkey.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if model.config.hotkey == .function {
                    HStack {
                        Text("Set the Globe key action to Do Nothing to avoid opening the emoji picker.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("Keyboard Settings…", action: model.openKeyboardSettings)
                    }
                }
                Picker("Microphone", selection: $model.config.microphoneUID) {
                    Text("System Default").tag("")
                    if !model.devices.isEmpty { Divider() }
                    ForEach(model.devices, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
                    if !model.config.microphoneUID.isEmpty && !model.devices.contains(where: { $0.uniqueID == model.config.microphoneUID }) {
                        Text("Unavailable Microphone").tag(model.config.microphoneUID)
                    }
                }
            } header: { Text("Input") }

            Section {
                Picker("Engine", selection: $model.engine) {
                    #if arch(arm64)
                    Text("Parakeet").tag(TranscriptionEngineKind.parakeet)
                    #else
                    if model.config.engine == .parakeet {
                        Text("Parakeet (unavailable)").tag(TranscriptionEngineKind.parakeet)
                    }
                    #endif
                    Text("Whisper").tag(TranscriptionEngineKind.whisper)
                }
                .pickerStyle(.segmented)
                if model.config.engine == .whisper || model.config.language != "en" {
                    Picker("Language", selection: $model.config.language) {
                        ForEach(Config.languages, id: \.0) { Text($0.1).tag($0.0) }
                    }
                }
                if model.config.engine == .whisper {
                    let path = model.config.whisperConfig.modelPath
                    LabeledContent("Model") {
                        Text((path as NSString).lastPathComponent)
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(path)
                        Button("Choose…", action: model.chooseModel)
                            .accessibilityLabel("Choose Whisper model")
                    }
                }
                if case .failed(let message) = model.status {
                    HStack {
                        Label(message, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange).textSelection(.enabled)
                        Spacer()
                        Button("Retry") { model.onRetry?() }
                    }
                }
            } header: { Text("Speech recognition") } footer: {
                Text(model.config.engine == .parakeet
                     ? "Parakeet transcribes English on the Neural Engine."
                     : "For other languages or auto detection, use a multilingual model.")
            }

            Section {
                Picker("Punctuation", selection: $model.config.punctuationMode) {
                    Text("Automatic").tag(PunctuationMode.automatic)
                    Text("Off").tag(PunctuationMode.none)
                }
                Picker("Copy to clipboard", selection: $model.config.clipboardBehavior) {
                    Text("Always").tag(ClipboardBehavior.always)
                    Text("If paste is unconfirmed").tag(ClipboardBehavior.ifPasteFails)
                    Text("Never").tag(ClipboardBehavior.never)
                }
            } header: { Text("Output") } footer: {
                switch model.config.clipboardBehavior {
                case .never: Text("Inserts text directly in supported apps. Otherwise, find it in History.")
                case .ifPasteFails: Text("Lowkey restores your previous clipboard after a confirmed paste.")
                case .always: Text("Keeps a copy of each dictation on your clipboard after pasting.")
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: model.config.engine)
    }
}

private struct PrivacySettings: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section {
                permission("Microphone", symbol: "mic", detail: "Records your voice when you dictate.",
                           allowed: model.microphoneAllowed, action: model.requestMicrophone)
                permission("Accessibility", symbol: "accessibility", detail: "Listens for your shortcut and inserts text.",
                           allowed: model.accessibilityAllowed, action: model.requestAccessibility)
            } header: { Text("Permissions") }

            Section {
                LabeledContent("Saved dictations") {
                    Text("\(model.historyCount) of 80")
                        .monospacedDigit()
                }
                if model.pendingRecordingCount > 0 {
                    LabeledContent("Additional recordings on disk", value: String(model.pendingRecordingCount))
                }
                if let error = model.historyError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.open(Config.supportDirectory) }
                    Spacer()
                    Button("Clear History…", role: .destructive) { model.confirmingClear = true }
                        .disabled(model.historyCount + model.pendingRecordingCount == 0)
                }
            } header: { Text("History") } footer: {
                Text("Lowkey keeps the last 80 transcripts and their recordings on this Mac. Imported originals stay where you saved them.")
            }
            Section {
                Label("Speech recognition runs on this Mac. Only model downloads need an internet connection.", systemImage: "lock.shield")
                    .foregroundStyle(.secondary)
            }
        }
        .alert("Clear all dictation history?", isPresented: $model.confirmingClear) {
            Button("Clear History", role: .destructive, action: model.clearHistory)
            Button("Cancel", role: .cancel) {}
        } message: {
            let extra = model.pendingRecordingCount
            Text("This deletes all saved transcripts and their recordings."
                + (extra > 0 ? " It also deletes \(extra) additional \(extra == 1 ? "recording" : "recordings") left by earlier sessions." : "")
                + " This can’t be undone.")
        }
    }

    private func permission(_ title: String, symbol: String, detail: String, allowed: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if allowed {
                Label { Text("Allowed").foregroundStyle(.secondary) } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else {
                Button("Allow…", action: action).accessibilityLabel("Allow \(title) access")
            }
        }
        .padding(.vertical, 4)
    }
}

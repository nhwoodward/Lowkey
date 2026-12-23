import AppKit
import Foundation

enum DictationHotkey: String, CaseIterable, Codable {
    case rightCommand
    case leftCommand
    case rightOption
    case function

    var title: String {
        switch self {
        case .rightCommand: return "Right Command"
        case .leftCommand: return "Left Command"
        case .rightOption: return "Right Option"
        case .function: return "Fn"
        }
    }

    var keyCode: UInt16 {
        switch self {
        case .rightCommand: return 54
        case .leftCommand: return 55
        case .rightOption: return 61
        case .function: return 63
        }
    }

    var requiredFlag: NSEvent.ModifierFlags {
        switch self {
        case .rightCommand, .leftCommand: return .command
        case .rightOption: return .option
        case .function: return .function
        }
    }
}

enum ClipboardBehavior: String, Codable, CaseIterable {
    case always
    case ifPasteFails
    case never

    var title: String {
        switch self {
        case .always: return "Always"
        case .ifPasteFails: return "If paste fails"
        case .never: return "Never"
        }
    }
}

enum TranscriptionEngineKind: String, Codable, CaseIterable {
    // Selection is exclusive. Neither engine starts the other as a fallback.
    case parakeet
    case whisper

    static var platformDefault: Self {
        #if arch(x86_64)
        return .whisper
        #else
        return .parakeet
        #endif
    }

    var title: String {
        switch self {
        case .parakeet: return "Parakeet (Neural Engine)"
        case .whisper: return "Whisper (GPU)"
        }
    }
}

enum SelectedEngineError: LocalizedError {
    case parakeetNeedsAppleSilicon
    case parakeetNeedsEnglish

    var errorDescription: String? {
        switch self {
        case .parakeetNeedsAppleSilicon:
            return "Parakeet needs a Mac with Apple silicon. Choose Whisper instead."
        case .parakeetNeedsEnglish:
            return "Parakeet supports English only. Choose English, or Whisper for other languages."
        }
    }
}

// What the selected engine is doing, as every surface should describe it.
enum EngineStatus: Equatable {
    case preparing
    // First run only. The model library restarts its fraction for every
    // file, so there is no honest overall percentage to show.
    case downloading
    case ready
    case failed(String)

    var summary: String {
        switch self {
        case .preparing: return "Loading speech model…"
        case .downloading: return "Downloading speech model…"
        case .ready: return "Ready"
        case .failed(let message): return message
        }
    }
}

enum PunctuationMode: String, Codable, CaseIterable {
    case automatic
    case none

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .none: return "Off"
        }
    }
}

struct Config: Codable, Equatable {
    var engine: TranscriptionEngineKind
    var modelPath: String
    var whisperServerPath: String
    var host: String
    var port: Int
    var language: String
    var threads: Int
    var hotkey: DictationHotkey
    var showBarAlways: Bool
    var restoreClipboard: Bool
    var playSounds: Bool
    var hideFromDock: Bool
    var startAtLogin: Bool
    var autoPauseAudio: Bool
    var microphoneUID: String
    var clipboardBehavior: ClipboardBehavior
    var punctuationMode: PunctuationMode

    static let languages: [(String, String)] = [
        ("en", "English"),
        ("auto", "Auto detect"),
        ("es", "Spanish"),
        ("fr", "French"),
        ("de", "German"),
        ("it", "Italian"),
        ("pt", "Portuguese"),
        ("ja", "Japanese"),
        ("zh", "Chinese"),
    ]

    static var historyDirectory: URL { prepared(supportDirectory.appendingPathComponent("history", isDirectory: true)) }

    static let loopbackHost = "127.0.0.1"

    static var supportDirectory: URL {
        #if DEBUG
        // Development builds can run beside the installed app without sharing
        // preferences, recordings, history, or logs.
        if let path = ProcessInfo.processInfo.environment["LOWKEY_SUPPORT_DIRECTORY"], !path.isEmpty {
            return prepared(URL(fileURLWithPath: path, isDirectory: true), ownerOnly: true)
        }
        if Bundle.main.bundleIdentifier == "app.lowkey.development" {
            let root = Bundle.main.bundleURL.deletingLastPathComponent()
            return prepared(root.appendingPathComponent("development-support", isDirectory: true), ownerOnly: true)
        }
        #endif
        return installedSupportDirectory
    }

    private static let installedSupportDirectory: URL = {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let url = root.appendingPathComponent("Lowkey", isDirectory: true)
        let legacy = root.appendingPathComponent("Whisperly", isDirectory: true)
        if !FileManager.default.fileExists(atPath: url.path),
           FileManager.default.fileExists(atPath: legacy.path) {
            try? FileManager.default.moveItem(at: legacy, to: url)
        }
        return prepared(url, ownerOnly: true)
    }()

    static var modelsDirectory: URL { prepared(supportDirectory.appendingPathComponent("models", isDirectory: true)) }

    static var logsDirectory: URL { prepared(supportDirectory.appendingPathComponent("logs", isDirectory: true)) }

    // These paths are asked for constantly: once per history row, per log
    // line, per recording. Each directory is created once per launch.
    private static let preparedLock = NSLock()
    private static var preparedPaths: Set<String> = []

    private static func prepared(_ url: URL, ownerOnly: Bool = false) -> URL {
        preparedLock.lock()
        defer { preparedLock.unlock() }
        guard preparedPaths.insert(url.path).inserted else { return url }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if ownerOnly {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        return url
    }

    static var fileURL: URL {
        supportDirectory.appendingPathComponent("config.json")
    }

    static func forLaunch(from url: URL = fileURL) -> (config: Config, recovering: Bool) {
        do {
            return (try load(from: url), false)
        } catch {
            // A damaged file may have contained a request to never copy text.
            var safe = makeDefault()
            safe.clipboardBehavior = .never
            return (safe, true)
        }
    }

    static func load(from url: URL = fileURL) throws -> Config {
        do {
            let data = try Data(contentsOf: url)
            var next = try JSONDecoder().decode(Config.self, from: data)
            // Resolve old paths in memory. Reading preferences must never depend
            // on a successful migration write.
            next.threads = max(4, next.threads)
            next.whisperServerPath = resolvedWhisperServerPath(preferred: next.whisperServerPath)
            next.modelPath = resolvedModelPath(preferred: next.modelPath)
            return next
        } catch CocoaError.fileReadNoSuchFile {
            let defaults = Config.makeDefault()
            try defaults.save(to: url)
            return defaults
        }
    }

    static func resolvedWhisperServerPath(preferred: String) -> String {
        if FileManager.default.isExecutableFile(atPath: preferred) {
            return preferred
        }
        var candidates = [
            "/opt/homebrew/bin/whisper-server",
            "/usr/local/bin/whisper-server",
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("whisper-server").path)
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? preferred
    }

    // After the Whisperly -> Lowkey rename, saved configs still pointed at
    // Application Support/Whisperly. Follow the file, then the default model.
    static func resolvedModelPath(preferred: String) -> String {
        let fm = FileManager.default
        if fm.fileExists(atPath: preferred) { return preferred }
        if preferred.contains("/Whisperly/") {
            let rewritten = preferred.replacingOccurrences(of: "/Whisperly/", with: "/Lowkey/")
            if fm.fileExists(atPath: rewritten) { return rewritten }
        }
        let named = modelsDirectory.appendingPathComponent((preferred as NSString).lastPathComponent).path
        if fm.fileExists(atPath: named) { return named }
        for candidate in ["ggml-small.en-q5_1.bin", "ggml-small.bin"] {
            let fallback = modelsDirectory.appendingPathComponent(candidate).path
            if fm.fileExists(atPath: fallback) { return fallback }
        }
        return preferred
    }

    init(
        engine: TranscriptionEngineKind = .platformDefault,
        modelPath: String,
        whisperServerPath: String,
        host: String,
        port: Int,
        language: String,
        threads: Int,
        hotkey: DictationHotkey,
        showBarAlways: Bool,
        restoreClipboard: Bool,
        playSounds: Bool,
        hideFromDock: Bool,
        startAtLogin: Bool,
        autoPauseAudio: Bool,
        microphoneUID: String,
        clipboardBehavior: ClipboardBehavior,
        punctuationMode: PunctuationMode
    ) {
        self.engine = engine
        self.modelPath = modelPath
        self.whisperServerPath = whisperServerPath
        self.host = host
        self.port = port
        self.language = language
        self.threads = threads
        self.hotkey = hotkey
        self.showBarAlways = showBarAlways
        self.restoreClipboard = restoreClipboard
        self.playSounds = playSounds
        self.hideFromDock = hideFromDock
        self.startAtLogin = startAtLogin
        self.autoPauseAudio = autoPauseAudio
        self.microphoneUID = microphoneUID
        self.clipboardBehavior = clipboardBehavior
        self.punctuationMode = punctuationMode
    }

    static func makeDefault() -> Config {
        Config(
            modelPath: modelsDirectory.appendingPathComponent("ggml-small.en-q5_1.bin").path,
            whisperServerPath: resolvedWhisperServerPath(preferred: "/opt/homebrew/bin/whisper-server"),
            host: "127.0.0.1",
            port: 18789,
            language: "en",
            threads: 4,
            hotkey: .rightCommand,
            showBarAlways: false,
            restoreClipboard: false,
            playSounds: true,
            hideFromDock: true,
            startAtLogin: false,
            autoPauseAudio: false,
            microphoneUID: "",
            clipboardBehavior: .ifPasteFails,
            punctuationMode: .automatic
        )
    }

    init(from decoder: Decoder) throws {
        let fallback = Config.makeDefault()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decodeIfPresent(TranscriptionEngineKind.self, forKey: .engine) ?? fallback.engine
        modelPath = try c.decodeIfPresent(String.self, forKey: .modelPath) ?? fallback.modelPath
        whisperServerPath = try c.decodeIfPresent(String.self, forKey: .whisperServerPath) ?? fallback.whisperServerPath
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? fallback.host
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? fallback.port
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? fallback.language
        threads = try c.decodeIfPresent(Int.self, forKey: .threads) ?? fallback.threads
        hotkey = try c.decodeIfPresent(DictationHotkey.self, forKey: .hotkey) ?? fallback.hotkey
        showBarAlways = try c.decodeIfPresent(Bool.self, forKey: .showBarAlways) ?? fallback.showBarAlways
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? fallback.restoreClipboard
        playSounds = try c.decodeIfPresent(Bool.self, forKey: .playSounds) ?? fallback.playSounds
        hideFromDock = try c.decodeIfPresent(Bool.self, forKey: .hideFromDock) ?? fallback.hideFromDock
        startAtLogin = try c.decodeIfPresent(Bool.self, forKey: .startAtLogin) ?? fallback.startAtLogin
        autoPauseAudio = try c.decodeIfPresent(Bool.self, forKey: .autoPauseAudio) ?? fallback.autoPauseAudio
        microphoneUID = try c.decodeIfPresent(String.self, forKey: .microphoneUID) ?? fallback.microphoneUID
        if let stored = try c.decodeIfPresent(ClipboardBehavior.self, forKey: .clipboardBehavior) {
            clipboardBehavior = stored
        } else if restoreClipboard {
            clipboardBehavior = .ifPasteFails
        } else {
            clipboardBehavior = fallback.clipboardBehavior
        }
        punctuationMode = try c.decodeIfPresent(PunctuationMode.self, forKey: .punctuationMode) ?? fallback.punctuationMode
    }

    var selectedEngineError: SelectedEngineError? {
        guard engine == .parakeet else { return nil }
        #if arch(x86_64)
        return .parakeetNeedsAppleSilicon
        #else
        return language == "en" ? nil : .parakeetNeedsEnglish
        #endif
    }

    var whisperConfig: Config {
        var next = self
        if language != "en", (modelPath as NSString).lastPathComponent.contains(".en") {
            let directory = URL(fileURLWithPath: modelPath).deletingLastPathComponent()
            for name in ["ggml-small-q5_1.bin", "ggml-small.bin", "ggml-base.bin"] {
                let url = directory.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { next.modelPath = url.path; break }
            }
        }
        return next
    }

    var engineIdentity: String {
        "\(engine.rawValue)|\(whisperServerPath)|\(modelPath)|\(bindHost)|\(bindPort)|\(language)|\(effectiveThreads)"
    }

    // Never bind or POST off-box, even if config.json was edited by hand.
    var bindHost: String { Self.loopbackHost }

    var bindPort: Int {
        let raw = port == 0 ? 18789 : port
        return min(65_535, max(raw, 1_024))
    }

    // Old builds stored threads=2. The server default is 4, and this
    // machine reports 6 logical cores. Two threads makes short clips wait.
    var effectiveThreads: Int {
        min(8, max(threads < 4 ? 4 : threads, 2))
    }

    func save(to url: URL = Self.fileURL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        // Preserve a damaged or newer config before the first deliberate change.
        do {
            let original = try Data(contentsOf: url)
            if (try? JSONDecoder().decode(Self.self, from: original)) == nil {
                let backup = url.deletingLastPathComponent().appendingPathComponent("config-recovery-\(UUID()).json")
                try original.write(to: backup, options: .withoutOverwriting)
            }
        } catch CocoaError.fileReadNoSuchFile {
            // First launch.
        }
        try data.write(to: url, options: .atomic)
    }

    var baseURL: URL {
        URL(string: "http://\(bindHost):\(bindPort)")!
    }

    var inferenceURL: URL {
        baseURL.appendingPathComponent("inference")
    }
}

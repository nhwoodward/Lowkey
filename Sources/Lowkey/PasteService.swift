import AppKit
import ApplicationServices
import Carbon
import Darwin

struct PasteTarget {
    // AppKit can identify a running application while reporting PID -1.
    // Retain its identity so those apps work and a reused PID cannot match.
    let application: NSRunningApplication?
    var weztermPaneID: String?
    var weztermSocket: String?
    var requiresCapturedPane = false

    var pid: pid_t { application?.processIdentifier ?? 0 }
    var bundleIdentifier: String { application?.bundleIdentifier ?? "" }
    var localizedName: String { application?.localizedName ?? "" }

    var isCurrentApplication: Bool {
        application?.isEqual(NSRunningApplication.current) ?? false
    }

    var isValidDestination: Bool {
        guard let application else { return false }
        return !application.isTerminated && !isCurrentApplication
    }

    func matches(_ other: NSRunningApplication?) -> Bool {
        guard let application, !application.isTerminated,
              let other, !other.isTerminated else { return false }
        return application.isEqual(other)
    }

    @discardableResult
    func activate() -> Bool {
        guard isValidDestination else { return false }
        return application?.activate(options: []) ?? false
    }

    // Deliberately cheap: no process spawns. This runs on the main thread the
    // instant recording starts. The wezterm pane, which needs a CLI call, is
    // resolved asynchronously afterwards or lazily at paste time.
    static func capture() -> PasteTarget {
        PasteTarget(application: NSWorkspace.shared.frontmostApplication)
    }

    var isWezTerm: Bool {
        weztermPaneID != nil || bundleIdentifier.lowercased() == "com.github.wez.wezterm"
            || localizedName.lowercased() == "wezterm"
    }

    func permitsWeztermDelivery(to pane: String, socket: String?) -> Bool {
        guard let socket, let paneNumber = UInt64(pane), String(paneNumber) == pane else { return false }
        // Pane numbers are local to a single WezTerm instance. Reuse only
        // the captured pane on the original endpoint. History paste has no
        // preselected pane, so it uses the current one.
        if let weztermPaneID {
            return weztermPaneID == pane && weztermSocket == socket
        }
        return !requiresCapturedPane && weztermSocket == nil
    }
}

enum PasteService {
    private static let logURL = Config.logsDirectory.appendingPathComponent("paste.log")
    private static let deliveryQueue = DispatchQueue(label: "app.lowkey.paste", qos: .userInitiated)
    private static let settleDelay: TimeInterval = 0.10
    private static let keyGap: useconds_t = 10_000

    static func promptAccessibilityIfNeeded() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    enum PasteOutcome: Equatable {
        case succeeded
        case unknown
        case copied(changeCount: Int)
        case history

        // Saving History may outlast the paste. Check ownership again when
        // the result actually reaches the UI.
        @MainActor
        func verified(on board: NSPasteboard? = nil) -> PasteOutcome {
            if case .copied(let count) = self, (board ?? .general).changeCount != count {
                return .history
            }
            return self
        }
    }

    enum Attempt { case succeeded, failed, unknown }

    // Keep the requested policy and clipboard ownership together until delivery
    // completes. A change in Settings midway through a paste affects the next one.
    @MainActor
    final class DeliveryClipboard {
        private let board: NSPasteboard?
        private let initialCount: Int?
        private let behavior: ClipboardBehavior
        private var snapshot: ClipboardSnapshot?

        init(_ behavior: ClipboardBehavior, board: NSPasteboard? = nil) {
            self.behavior = behavior
            self.board = behavior == .never ? nil : (board ?? .general)
            initialCount = self.board?.changeCount
        }

        func stage(_ text: String, forKeystroke: Bool) -> Bool {
            guard let board, board.changeCount == initialCount else { return false }
            snapshot = writeClipboard(text, board: board, preserving: forKeystroke && behavior == .ifPasteFails)
            return contains(text)
        }

        func contains(_ text: String) -> Bool {
            guard let board, let snapshot else { return false }
            return snapshot.contains(text, on: board)
        }

        func finish(_ attempt: Attempt, text: String, completion: ((PasteOutcome) -> Void)?) {
            // Direct delivery can finish without ever writing to the clipboard.
            if snapshot == nil, behavior == .always || attempt == .failed {
                _ = stage(text, forKeystroke: false)
            }
            switch attempt {
            case .failed:
                if let snapshot, contains(text) {
                    completion?(.copied(changeCount: snapshot.writtenChangeCount))
                } else {
                    completion?(.history)
                }
            case .unknown:
                // Unreadable fields are common. A second attempt could duplicate text.
                completion?(.unknown)
            case .succeeded:
                guard behavior == .ifPasteFails, let snapshot, let board else {
                    completion?(.succeeded)
                    return
                }
                // Give the destination time to consume the paste event. Never
                // restore over something the user has subsequently copied.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    restoreClipboard(snapshot, board: board)
                    completion?(.succeeded)
                }
            }
        }
    }

    @MainActor
    static func insert(
        _ text: String,
        into target: PasteTarget?,
        clipboard: ClipboardBehavior,
        afterActivation: Bool = false,
        waitingSince: CFTimeInterval = CACurrentMediaTime(),
        board: NSPasteboard? = nil,
        completion: ((PasteOutcome) -> Void)? = nil
    ) {
        guard !text.isEmpty else {
            completion?(.unknown)
            return
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["LOWKEY_NO_PASTE"] == "1" {
            log("insert skipped LOWKEY_NO_PASTE len=\(text.count)")
            DispatchQueue.main.async { completion?(.unknown) }
            return
        }
        #endif
        let transfer = DeliveryClipboard(clipboard, board: board)
        deliveryQueue.async {
            // A missing captured target must never be replaced with whichever
            // app happens to be frontmost after transcription.
            let result = deliver(text, to: target, afterActivation: afterActivation,
                                 directOnly: clipboard == .never, transfer: transfer, waitingSince: waitingSince)
            log("paste outcome=\(result) clipboard=\(clipboard.rawValue)")
            DispatchQueue.main.async {
                transfer.finish(result, text: text, completion: completion)
            }
        }
    }

    private static func deliver(
        _ text: String, to target: PasteTarget?, afterActivation: Bool,
        directOnly: Bool, transfer: DeliveryClipboard, waitingSince: CFTimeInterval
    ) -> Attempt {
        guard let target, target.isValidDestination else { return .failed }
        if afterActivation || !destinationStillFocused(target) {
            Thread.sleep(forTimeInterval: settleDelay)
        }
        guard destinationStillFocused(target) else { return .failed }
        if target.isWezTerm {
            // A CLI timeout does not prove nothing was inserted. Never retry
            // into a different pane or send a second copy via Command-V.
            guard let routing = weztermRouting(pid: target.pid),
                  let pane = focusedWeztermPane(using: routing),
                  target.permitsWeztermDelivery(to: pane, socket: routing.socket),
                  destinationStillFocused(target) else { return .failed }
            let sent = sendViaWezterm(text, pane: pane, routing: routing)
            log("wezterm sent=\(sent) pane=\(pane) wait=\(milliseconds(since: waitingSince))ms")
            return sent ? .succeeded : .failed
        }

        guard isTrusted() else { return .failed }
        if directOnly {
            return FocusedField.insert(text, into: target) ? .succeeded : .failed
        }

        // Keep AX probes off the keystroke path. A stalled accessibility
        // provider must not block the app or delay a regular paste.
        if waitForModifiersToClear() {
            Thread.sleep(forTimeInterval: settleDelay)
        }
        let ready = DispatchQueue.main.sync {
            destinationStillFocused(target) && !modifiersHeld() && transfer.stage(text, forKeystroke: true)
        }
        guard ready, destinationStillFocused(target), !modifiersHeld() else { return .failed }
        // Keep the key spacing sleeps off the UI thread. Recheck ownership
        // after Command goes down, immediately before posting V.
        let sent = postPasteKeystroke {
            DispatchQueue.main.sync { destinationStillFocused(target) && transfer.contains(text) }
        }
        guard sent else { return .failed }
        log("keystroke sent wait=\(milliseconds(since: waitingSince))ms")
        return detectKeystrokeOutcome(text: text, target: target)
    }

    private static func destinationStillFocused(_ target: PasteTarget) -> Bool {
        target.matches(NSWorkspace.shared.frontmostApplication) && !IsSecureEventInputEnabled()
    }

    private static func milliseconds(since start: CFTimeInterval) -> Int {
        Int(((CACurrentMediaTime() - start) * 1000).rounded())
    }

    // Probe only after the keystroke, and only from this background thread.
    // paste.log showed 6-7s freezes when a probe ran under
    // DispatchQueue.main.sync: the AX round trip to WezTerm hit its 6s
    // default timeout while the main thread sat blocked.
    private static func detectKeystrokeOutcome(text: String, target: PasteTarget) -> Attempt {
        Thread.sleep(forTimeInterval: 0.08)
        guard destinationStillFocused(target) else { return .unknown }
        let after = FocusedField.probe()
        guard after.hasFocus, let value = after.value else {
            // No readable field. The keystroke may still have landed
            // (terminal, Chromium). Keep the clipboard; do not alarm.
            return .unknown
        }
        if value.contains(text) { return .succeeded }
        return .failed
    }

    private struct WeztermRouting {
        let binary: String
        let environment: [String: String]

        var socket: String? {
            environment["WEZTERM_UNIX_SOCKET"]
        }
    }

    private static func weztermRouting(pid: pid_t) -> WeztermRouting? {
        guard let binary = weztermBinary(), let environment = weztermEnvironment(pid: pid) else { return nil }
        return WeztermRouting(binary: binary, environment: environment)
    }

    static func focusedWeztermPaneInfo(pid: pid_t) -> (id: String, socket: String?)? {
        guard let routing = weztermRouting(pid: pid), let id = focusedWeztermPane(using: routing) else {
            return nil
        }
        return (id: id, socket: routing.socket)
    }

    private static func focusedWeztermPane(using routing: WeztermRouting) -> String? {
        guard let clients = runJSON(routing.binary, ["cli", "list-clients", "--format", "json"], timeout: 3.0, environment: routing.environment) as? [[String: Any]] else {
            log("wezterm list-clients failed")
            return nil
        }
        return focusedPaneID(in: clients)
    }

    static func focusedPaneID(in clients: [[String: Any]]) -> String? {
        let ranked = clients.compactMap { row -> (id: String, idle: Double)? in
            guard let raw = row["focused_pane_id"], let id = UInt64(String(describing: raw)) else { return nil }
            let idle = idleSeconds(row["idle_time"])
            return (id: String(id), idle: idle)
        }
        .sorted { $0.idle < $1.idle }
        guard let best = ranked.first,
              !ranked.contains(where: { $0.id != best.id && $0.idle == best.idle }) else { return nil }
        return best.id
    }

    private static func idleSeconds(_ value: Any?) -> Double {
        if let number = value as? Double { return number }
        if let number = value as? Int { return Double(number) }
        if let dict = value as? [String: Any] {
            let secs = (dict["secs"] as? Double) ?? Double(dict["secs"] as? Int ?? 0)
            let nanos = (dict["nanos"] as? Double) ?? Double(dict["nanos"] as? Int ?? 0)
            return secs + nanos / 1_000_000_000
        }
        return Double.greatestFiniteMagnitude
    }

    private static func runJSON(
        _ binary: String,
        _ arguments: [String],
        timeout: TimeInterval,
        environment: [String: String]
    ) -> Any? {
        let result = TimedProcess.run(
            executable: binary,
            arguments: arguments,
            environment: environment,
            timeout: timeout
        )
        guard result.status == 0, !result.stdout.isEmpty else {
            log("wezterm cli status=\(result.status) bytes=\(result.stdout.count)")
            return nil
        }
        return try? JSONSerialization.jsonObject(with: result.stdout)
    }

    struct ClipboardSnapshot {
        let items: [[NSPasteboard.PasteboardType: Data]]
        let writtenChangeCount: Int

        func contains(_ text: String, on board: NSPasteboard) -> Bool {
            board.changeCount == writtenChangeCount && board.string(forType: .string) == text
        }
    }

    // Saving reads every representation of whatever is on the clipboard,
    // which can be large. Pass `preserving: false` when it will not be restored.
    @discardableResult
    static func writeClipboard(_ text: String, board: NSPasteboard = .general, preserving: Bool = true) -> ClipboardSnapshot? {
        let previousCount = board.changeCount
        let saved = !preserving ? [] : (board.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
        let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let autoGenerated = NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType")
        // Requesting a promised representation can block while its provider
        // generates data. A copy during that wait belongs to the user.
        guard board.changeCount == previousCount else { return nil }
        let count = board.declareTypes([.string, transient, concealed, autoGenerated], owner: nil)
        board.setString(text, forType: .string)
        for type in [transient, concealed, autoGenerated] { board.setString("", forType: type) }
        return ClipboardSnapshot(items: saved, writtenChangeCount: count)
    }

    static func restoreClipboard(_ saved: ClipboardSnapshot, board: NSPasteboard = .general) {
        guard board.changeCount == saved.writtenChangeCount else { return }
        let items = saved.items.map { representations -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            return item
        }
        guard board.changeCount == saved.writtenChangeCount else { return }
        board.clearContents()
        if !items.isEmpty { board.writeObjects(items) }
    }

    private static func modifiersHeld() -> Bool {
        let ns = NSEvent.modifierFlags.intersection([.command, .option, .shift, .control])
        let cg = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskAlternate, .maskShift, .maskControl])
        return !ns.isEmpty || !cg.isEmpty
    }

    // Returns whether a modifier was down when the wait began.
    @discardableResult
    private static func waitForModifiersToClear() -> Bool {
        let deadline = Date().addingTimeInterval(1.0)
        var held = false
        while Date() < deadline {
            if !modifiersHeld() { return held }
            held = true
            Thread.sleep(forTimeInterval: 0.025)
        }
        return held
    }

    private static func postPasteKeystroke(stillCurrent: () -> Bool) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        guard
            let cmdDown = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: true),
            let vDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true),
            let vUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false),
            let cmdUp = CGEvent(keyboardEventSource: source, virtualKey: 0x37, keyDown: false)
        else { return false }
        cmdDown.flags = .maskCommand
        vDown.flags = .maskCommand
        vUp.flags = .maskCommand
        cmdDown.post(tap: .cghidEventTap)
        defer { cmdUp.post(tap: .cghidEventTap) }
        usleep(keyGap)
        guard stillCurrent() else { return false }
        vDown.post(tap: .cghidEventTap)
        usleep(keyGap)
        vUp.post(tap: .cghidEventTap)
        usleep(keyGap)
        return true
    }

    private static func weztermBinary() -> String? {
        let paths = [
            "/opt/homebrew/bin/wezterm",
            "/Applications/WezTerm.app/Contents/MacOS/wezterm",
            "/usr/local/bin/wezterm",
        ]
        return paths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    private static func sendViaWezterm(_ text: String, pane: String, routing: WeztermRouting) -> Bool {
        let arguments = ["cli", "send-text", "--pane-id", pane]
        let result = TimedProcess.run(
            executable: routing.binary,
            arguments: arguments,
            stdin: Data(text.utf8),
            environment: routing.environment,
            timeout: 3.0
        )
        if result.status != 0 {
            log("wezterm send-text status=\(result.status) pane=\(pane)")
        }
        return result.status == 0
    }

    private static func isLiveWeztermSocket(at path: String) -> Bool {
        let bytes = Array(path.utf8)
        var address = sockaddr_un()
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard !bytes.isEmpty, bytes.count < capacity else { return false }

        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (index, byte) in bytes.enumerated() {
                buffer[index] = byte
            }
        }
        address.sun_family = sa_family_t(AF_UNIX)

        let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { addressPointer in
                Darwin.connect(descriptor, addressPointer, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
    }

    // Do not send a transcript to a different GUI instance simply because
    // its socket is newer or was inherited from the launching shell.
    private static func weztermEnvironment(pid: pid_t) -> [String: String]? {
        guard pid > 0 else { return nil }
        var env = ProcessInfo.processInfo.environment
        env.removeValue(forKey: "WEZTERM_PANE")
        let name = "gui-sock-\(pid)"
        if let inherited = env["WEZTERM_UNIX_SOCKET"],
           (inherited as NSString).lastPathComponent == name, isLiveWeztermSocket(at: inherited) {
            return env
        }
        let directory = env["XDG_RUNTIME_DIR"].map { URL(fileURLWithPath: $0).appendingPathComponent("wezterm") }
        let standard = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/wezterm")
        for base in [directory, standard].compactMap({ $0 }) {
            let path = base.appendingPathComponent(name).path
            guard isLiveWeztermSocket(at: path) else { continue }
            env["WEZTERM_UNIX_SOCKET"] = path
            return env
        }
        return nil
    }

    private enum FocusedField {
        // Never mode can replace a selection in accessible native text
        // fields without publishing the transcript on any pasteboard.
        static func insert(_ text: String, into target: PasteTarget) -> Bool {
            guard target.pid > 0 else { return false }
            let app = AXUIElementCreateApplication(target.pid)
            AXUIElementSetMessagingTimeout(app, 0.35)
            func focusedElement() -> AXUIElement? {
                var element: CFTypeRef?
                guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &element) == .success,
                      let element, CFGetTypeID(element) == AXUIElementGetTypeID() else { return nil }
                return (element as! AXUIElement)
            }
            guard let field = focusedElement() else { return false }
            AXUIElementSetMessagingTimeout(field, 0.35)
            var role: CFTypeRef?
            var subrole: CFTypeRef?
            var writable = DarwinBoolean(false)
            let selection = kAXSelectedTextAttribute as CFString
            guard AXUIElementCopyAttributeValue(field, kAXRoleAttribute as CFString, &role) == .success,
                  let roleName = role as? String, [kAXTextFieldRole, kAXTextAreaRole].contains(roleName) else { return false }
            let subroleStatus = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
            guard [.success, .attributeUnsupported, .noValue].contains(subroleStatus),
                  subrole as? String != kAXSecureTextFieldSubrole,
                  AXUIElementIsAttributeSettable(field, selection, &writable) == .success, writable.boolValue,
                  let current = focusedElement(), CFEqual(current, field),
                  destinationStillFocused(target) else { return false }
            return AXUIElementSetAttributeValue(field, selection, text as CFString) == .success
        }

        struct Probe {
            var hasFocus: Bool
            var value: String?
        }

        static func probe() -> Probe {
            let system = AXUIElementCreateSystemWide()
            // Cap every AX round trip at half a second. The system default is
            // 6 seconds, and an app that ignores AX (WezTerm, Chromium) makes
            // the caller eat all of it. A lost answer is fine: unknown already
            // means "keep the clipboard, don't alarm".
            AXUIElementSetMessagingTimeout(system, 0.5)
            var focused: CFTypeRef?
            guard AXUIElementCopyAttributeValue(
                system,
                kAXFocusedUIElementAttribute as CFString,
                &focused
            ) == .success, let focused else {
                return Probe(hasFocus: false, value: nil)
            }
            let element = focused as! AXUIElement
            AXUIElementSetMessagingTimeout(element, 0.5)
            var role: CFTypeRef?
            _ = AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
            let roleName = role as? String ?? ""
            if Self.nonEditableRoles.contains(roleName) {
                return Probe(hasFocus: false, value: nil)
            }
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success,
               let text = value as? String {
                return Probe(hasFocus: true, value: text)
            }
            return Probe(hasFocus: true, value: nil)
        }

        private static let nonEditableRoles: Set<String> = [
            "AXWindow", "AXApplication", "AXToolbar", "AXMenuBar", "AXMenu",
            "AXMenuItem", "AXButton", "AXImage", "AXSplitter", "AXScrollBar",
            "AXTabGroup", "AXRadioButton", "AXCheckBox", "AXSlider",
        ]
    }

    static func log(_ line: String) {
        AppLog.write(to: logURL, line)
    }
}

enum TimedProcess {
    struct Result {
        var status: Int32
        var stdout: Data
    }

    static func run(
        executable: String,
        arguments: [String],
        stdin: Data? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval
    ) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment {
            process.environment = environment
        }
        let out = Pipe()
        let input = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = stdin == nil ? FileHandle.nullDevice : input
        do {
            try process.run()
        } catch {
            return Result(status: -1, stdout: Data())
        }
        try? out.fileHandleForWriting.close()
        defer { try? out.fileHandleForReading.close(); try? input.fileHandleForWriting.close() }
        let readFD = out.fileHandleForReading.fileDescriptor
        let writeFD = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(readFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(writeFD, F_SETFL, O_NONBLOCK)
        _ = fcntl(writeFD, F_SETNOSIGPIPE, 1)
        var offset = 0
        var inputClosed = stdin == nil
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16384)
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while true {
            // Drain while the child runs. Waiting for termination first can
            // deadlock any CLI that fills its stdout pipe.
            while Date() < deadline {
                let count = Darwin.read(readFD, &buffer, buffer.count)
                guard count > 0 else { break }
                data.append(contentsOf: buffer.prefix(count))
                if data.count > 8 * 1024 * 1024 { timedOut = true; break }
            }
            if !process.isRunning { break }
            if Date() >= deadline || timedOut { timedOut = true; break }
            if let stdin, !inputClosed {
                if offset < stdin.count {
                    let written = stdin.withUnsafeBytes { bytes in
                        Darwin.write(writeFD, bytes.baseAddress!.advanced(by: offset), min(16384, stdin.count - offset))
                    }
                    if written > 0 { offset += written }
                    else if written < 0, errno != EAGAIN && errno != EINTR {
                        try? input.fileHandleForWriting.close()
                        inputClosed = true
                    }
                }
                if offset == stdin.count {
                    try? input.fileHandleForWriting.close()
                    inputClosed = true
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        if timedOut {
            process.terminate()
            let killDeadline = Date().addingTimeInterval(0.3)
            while process.isRunning, Date() < killDeadline { Thread.sleep(forTimeInterval: 0.01) }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            return Result(status: -1, stdout: Data())
        }
        while data.count <= 8 * 1024 * 1024 {
            let count = Darwin.read(readFD, &buffer, buffer.count)
            guard count > 0 else { break }
            data.append(contentsOf: buffer.prefix(count))
        }
        // A successful exit cannot confirm delivery of bytes that never
        // reached the pipe. This can happen when a CLI exits early.
        if let stdin, offset != stdin.count, process.terminationStatus == 0 {
            return Result(status: -1, stdout: data)
        }
        return Result(status: process.terminationStatus, stdout: data)
    }
}

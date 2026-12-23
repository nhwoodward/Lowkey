import Darwin
import Foundation

struct HistoryItem: Codable, Equatable {
    var id: UUID
    var text: String
    var createdAt: Date
    var duration: TimeInterval
    var language: String
    var audioFileName: String?

    var audioURL: URL? { audioURL(in: Config.historyDirectory) }

    func audioURL(in directory: URL) -> URL? {
        guard let name = audioFileName, name == (name as NSString).lastPathComponent,
              !name.isEmpty, name != ".", name != "..", !name.contains("\0") else { return nil }
        return directory.appendingPathComponent(name)
    }
}

final class HistoryStore {
    static let shared = HistoryStore()
    private let limit = 80
    private(set) var items: [HistoryItem] = []
    private(set) var lastError: String?
    var pendingRecordingCount: Int { pendingRecordings.count }

    private let fileURL: URL
    private let audioDirectory: URL
    private let audioWriter = DispatchQueue(label: "app.lowkey.history.audio", qos: .utility)
    private var listeners: [UUID: () -> Void] = [:]
    private var savedRecordings: Set<URL> = []
    private var pendingRecordings: Set<URL> = []
    private var unreadableIndex = false
    private var clearGeneration = 0

    init(directory: URL = Config.supportDirectory) {
        fileURL = directory.appendingPathComponent("history.json")
        audioDirectory = directory.appendingPathComponent("history", isDirectory: true)
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            items = try decoder.decode([HistoryItem].self, from: data)
            savedRecordings = recordingURLs(for: items)
        } catch CocoaError.fileReadNoSuchFile {
            // New installation.
        } catch {
            // Never replace an unreadable history with an empty one.
            unreadableIndex = true
            lastError = "History couldn’t be read. The original files are intact."
            return
        }

        // Older versions saved failed takes under tmp. Discover these and any
        // interrupted writes, but only remove them on an explicit Clear History.
        for folder in [directory.appendingPathComponent("tmp", isDirectory: true), audioDirectory] {
            do {
                guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
                let files = try FileManager.default.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                for file in files where file.pathExtension == "wav" {
                    let url = folder.appendingPathComponent(file.lastPathComponent)
                    guard !savedRecordings.contains(url),
                          UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil else { continue }
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    if info.isRegularFile == true, info.isSymbolicLink != true { pendingRecordings.insert(url) }
                }
            } catch CocoaError.fileReadNoSuchFile {
                continue
            } catch {
                lastError = "Some recordings couldn’t be checked. Open the folder in Finder to review them."
            }
        }
    }

    @discardableResult
    func observe(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        listeners[id] = handler
        return id
    }

    func stopObserving(_ id: UUID) {
        listeners.removeValue(forKey: id)
    }

    // Only successful transcripts reach this point. The store writes its own
    // copy from PCM and never needs the original import URL. Audio encoding
    // and writes stay off the main thread and run in parallel with paste.
    func add(text: String, duration: TimeInterval, language: String, pcm: Data, completion: @escaping () -> Void) {
        let id = UUID()
        let createdAt = Date()
        let url = audioDirectory.appendingPathComponent(id.uuidString + ".wav")
        let canSave = !unreadableIndex
        let generation = clearGeneration
        audioWriter.async {
            let saved: Bool
            do {
                if canSave {
                    try FileManager.default.createDirectory(at: self.audioDirectory, withIntermediateDirectories: true)
                    try Recorder.wav(from: pcm).write(to: url, options: .atomic)
                }
                saved = canSave
            } catch {
                saved = false
            }
            DispatchQueue.main.async {
                defer { completion() }
                guard self.clearGeneration == generation else {
                    if saved { self.removeRecording(url) }
                    self.notifyObservers()
                    return
                }
                let item = HistoryItem(id: id, text: text, createdAt: createdAt, duration: duration,
                                       language: language, audioFileName: saved ? url.lastPathComponent : nil)
                var next = [item] + self.items.prefix(self.limit - 1)
                if self.commit(next) {
                    if !saved { self.lastError = "Transcript saved without audio." }
                } else {
                    // Keep the words available for Paste Last even on a full disk.
                    next[0].audioFileName = nil
                    self.items = next
                    if saved { self.removeRecording(url) }
                }
            }
        }
    }

    @discardableResult
    func delete(id: UUID) -> Bool {
        commit(items.filter { $0.id != id })
    }

    @discardableResult
    func clearAll() -> Bool {
        guard commit([]) else { return false }
        clearGeneration += 1
        for url in pendingRecordings { removeRecording(url) }
        return pendingRecordings.isEmpty
    }

    private func notifyObservers() {
        DispatchQueue.main.async { self.listeners.values.forEach { $0() } }
    }

    private func recordingURLs(for list: [HistoryItem]) -> Set<URL> {
        Set(list.compactMap { $0.audioURL(in: audioDirectory) })
    }

    // Write the new index first. If that fails, no audio belonging to the
    // last durable index is removed, including on trim or Clear History.
    private func commit(_ next: [HistoryItem]) -> Bool {
        defer { notifyObservers() }
        guard !unreadableIndex else { return false }
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(next).write(to: fileURL, options: .atomic)
        } catch {
            lastError = "History couldn’t be saved. Check free space and folder permissions."
            return false
        }
        lastError = nil
        items = next
        let retained = recordingURLs(for: next)
        for url in savedRecordings.subtracting(retained) { removeRecording(url) }
        savedRecordings = retained
        return true
    }

    private func removeRecording(_ url: URL) {
        // unlink never recursively deletes a directory, even if the
        // index or a file was replaced while the app was running.
        if unlink(url.path) == 0 || errno == ENOENT {
            pendingRecordings.remove(url)
        } else {
            pendingRecordings.insert(url)
            lastError = "Some recordings couldn’t be deleted. Try Clear History again."
        }
    }
}

import XCTest
@testable import Lowkey

final class HistoryTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var history: URL { root.appendingPathComponent("history", isDirectory: true) }
    private var index: URL { root.appendingPathComponent("history.json") }
    private let pcm = Data(repeating: 57, count: 32_000)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func add(_ text: String, to store: HistoryStore, samples: Data? = nil) {
        let written = expectation(description: "history saved")
        store.add(text: text, duration: 1, language: "en", pcm: samples ?? pcm) {
            written.fulfill()
        }
        wait(for: [written], timeout: 5)
    }

    func testExplicitClearRemovesFailedRecordingButUpgradeLeavesItAlone() throws {
        let tmp = root.appendingPathComponent("tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        // The failed take path used by previous releases, plus an interrupted save.
        let failed = tmp.appendingPathComponent(UUID().uuidString + ".wav")
        let interrupted = history.appendingPathComponent(UUID().uuidString + ".wav")
        let original = tmp.appendingPathComponent("original.wav")
        let other = tmp.appendingPathComponent(UUID().uuidString + ".txt")
        for url in [failed, interrupted, original, other] { try Recorder.wav(from: pcm).write(to: url) }

        let store = HistoryStore(directory: root)
        XCTAssertEqual(store.pendingRecordingCount, 2)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: failed.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: interrupted.path))
        XCTAssertTrue(store.clearAll())
        XCTAssertEqual(store.pendingRecordingCount, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: failed.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: interrupted.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testImportAndDeletePreserveOriginalAudio() throws {
        let source = root.appendingPathComponent("voice-note.wav")
        let bytes = Recorder.wav(from: pcm)
        try bytes.write(to: source)
        let imported = try ImportedAudio.prepare(source)
        let store = HistoryStore(directory: root)
        add("A voice note", to: store, samples: imported.pcm)
        let restored = HistoryStore(directory: root)
        let item = try XCTUnwrap(restored.items.first)
        let url = try XCTUnwrap(item.audioURL(in: history))
        XCTAssertEqual(try Data(contentsOf: url), Recorder.wav(from: imported.pcm))
        XCTAssertEqual(restored.pendingRecordingCount, 0)
        XCTAssertTrue(restored.delete(id: item.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
    }

    func testTrimRemovesOnlyExpiredAudioAndClearSurvivesReload() throws {
        let store = HistoryStore(directory: root)
        XCTAssertNil(store.lastError)
        for i in 0...80 { add("Dictation \(i)", to: store, samples: Data(count: 640)) }
        XCTAssertEqual(store.items.count, 80)
        XCTAssertEqual(store.items.last?.text, "Dictation 1")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: history.path).count, 80)
        let restored = HistoryStore(directory: root)
        XCTAssertEqual(restored.pendingRecordingCount, 0)
        XCTAssertTrue(restored.clearAll())
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: history.path).isEmpty)
        XCTAssertTrue(HistoryStore(directory: root).items.isEmpty)
    }

    func testClearDoesNotResurrectAnInFlightRecording() throws {
        let store = HistoryStore(directory: root)
        add("First", to: store)
        let finished = expectation(description: "pending audio write resolved")
        store.add(text: "In flight", duration: 1, language: "en", pcm: pcm) { finished.fulfill() }
        XCTAssertTrue(store.clearAll())
        wait(for: [finished], timeout: 5)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertTrue(HistoryStore(directory: root).items.isEmpty)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: history.path).isEmpty)
    }

    func testDeleteFailureDoesNotRecursivelyRemoveAReplacedRecording() throws {
        let store = HistoryStore(directory: root)
        add("First", to: store)
        let item = try XCTUnwrap(store.items.first)
        let audio = try XCTUnwrap(item.audioURL(in: history))
        try FileManager.default.removeItem(at: audio)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: false)
        let other = audio.appendingPathComponent("keep.txt")
        try Data().write(to: other)
        XCTAssertFalse(store.clearAll())
        XCTAssertEqual(store.pendingRecordingCount, 1)
        XCTAssertNotNil(store.lastError)
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
        try FileManager.default.removeItem(at: audio)
        XCTAssertTrue(store.clearAll())
        XCTAssertNil(store.lastError)
        XCTAssertEqual(store.pendingRecordingCount, 0)
    }

    func testCorruptIndexIsNotOverwrittenByNextTake() throws {
        let damaged = Data("not JSON".utf8)
        try damaged.write(to: index)
        let store = HistoryStore(directory: root)
        XCTAssertNotNil(store.lastError)
        add("Keep these words", to: store)
        XCTAssertEqual(store.items.first?.text, "Keep these words")
        XCTAssertFalse(store.clearAll())
        XCTAssertEqual(try Data(contentsOf: index), damaged)
        XCTAssertFalse(FileManager.default.fileExists(atPath: history.path))
    }

    func testFailedIndexWritePreservesPriorAudioAndKeepsNewTextInMemory() throws {
        let store = HistoryStore(directory: root)
        add("First", to: store)
        let first = try XCTUnwrap(store.items.first)
        let audio = try XCTUnwrap(first.audioURL(in: history))
        try FileManager.default.moveItem(at: index, to: root.appendingPathComponent("backup.json"))
        try FileManager.default.createDirectory(at: index, withIntermediateDirectories: false)
        XCTAssertFalse(store.delete(id: first.id))
        XCTAssertFalse(store.clearAll())
        XCTAssertNotNil(store.lastError)
        XCTAssertEqual(store.items, [first])
        add("Second", to: store)
        XCTAssertEqual(store.items.first?.text, "Second")
        XCTAssertNil(store.items.first?.audioFileName)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: history.path), [audio.lastPathComponent])
    }
}

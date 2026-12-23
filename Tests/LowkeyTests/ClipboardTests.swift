import AppKit
import XCTest
@testable import Lowkey

final class ClipboardTests: XCTestCase {
    func testRestoresAllRepresentationsAndEmptyClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        let png = Data([137, 80, 78, 71])
        item.setData(png, forType: .png)
        item.setString("file:///tmp/example.txt", forType: .fileURL)
        board.writeObjects([item])
        let snapshot = try XCTUnwrap(PasteService.writeClipboard("Dictation", board: board))
        XCTAssertEqual(board.string(forType: .string), "Dictation")
        PasteService.restoreClipboard(snapshot, board: board)
        XCTAssertEqual(board.data(forType: .png), png)
        XCTAssertEqual(board.string(forType: .fileURL), "file:///tmp/example.txt")
        board.clearContents()
        let empty = try XCTUnwrap(PasteService.writeClipboard("Dictation", board: board))
        PasteService.restoreClipboard(empty, board: board)
        XCTAssertNil(board.string(forType: .string))
    }
    func testSkipsSavingWhenNothingWillBeRestored() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let snapshot = try XCTUnwrap(PasteService.writeClipboard("Dictation", board: board, preserving: false))
        XCTAssertTrue(snapshot.items.isEmpty)
        XCTAssertEqual(board.string(forType: .string), "Dictation")
        XCTAssertEqual(snapshot.writtenChangeCount, board.changeCount, "The paste guard still needs the change count")
    }
    func testDoesNotOverwriteNewClipboardEvenWhenTextMatches() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let snapshot = try XCTUnwrap(PasteService.writeClipboard("Dictation", board: board))
        board.clearContents()
        board.setString("Dictation", forType: .string)
        PasteService.restoreClipboard(snapshot, board: board)
        XCTAssertEqual(board.string(forType: .string), "Dictation")
    }
}

@MainActor
final class DeliveryTests: XCTestCase {
    func testNeverDoesNotEvenTemporarilyWriteWhenDeliveryFails() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("Original", forType: .string)
        let count = board.changeCount
        let result = await withCheckedContinuation { continuation in
            PasteService.insert("Private transcript", into: nil, clipboard: .never, board: board) {
                continuation.resume(returning: $0)
            }
        }
        XCTAssertEqual(result, .history)
        XCTAssertEqual(board.changeCount, count)
        XCTAssertEqual(board.string(forType: .string), "Original")
    }

    func testUnavailableTargetCopiesOnlyWhenRequestedAndStillOwned() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for mode in [ClipboardBehavior.ifPasteFails, .always] {
            let result = await withCheckedContinuation { continuation in
                PasteService.insert("Dictation", into: nil, clipboard: mode, board: board) {
                    continuation.resume(returning: $0)
                }
            }
            XCTAssertEqual(result, .copied(changeCount: board.changeCount))
            XCTAssertEqual(board.string(forType: .string), "Dictation")
            board.clearContents()
            board.setString("Copied before the message appeared", forType: .string)
            XCTAssertEqual(result.verified(on: board), .history)
        }
    }

    func testNewCopyDuringDeliveryIsPreservedAndNoPasteIsSuggested() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for mode in [ClipboardBehavior.ifPasteFails, .always] {
            for alreadyStaged in [true, false] {
                let transfer = PasteService.DeliveryClipboard(mode, board: board)
                if alreadyStaged { XCTAssertTrue(transfer.stage("Dictation", forKeystroke: true)) }
                board.clearContents()
                board.setString("New copy", forType: .string)
                var result: PasteService.PasteOutcome?
                transfer.finish(.failed, text: "Dictation") { result = $0 }
                XCTAssertEqual(result, .history)
                XCTAssertEqual(board.string(forType: .string), "New copy")
            }
        }
    }

    func testSuccessfulDirectInsertionUsesClipboardOnlyForAlways() {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for mode in ClipboardBehavior.allCases {
            board.clearContents()
            board.setString("Original", forType: .string)
            let count = board.changeCount
            let transfer = PasteService.DeliveryClipboard(mode, board: board)
            var result: PasteService.PasteOutcome?
            transfer.finish(.succeeded, text: "Dictation") { result = $0 }
            XCTAssertEqual(result, .succeeded)
            XCTAssertEqual(board.string(forType: .string), mode == .always ? "Dictation" : "Original")
            if mode != .always { XCTAssertEqual(count, board.changeCount) }
        }
    }

    func testAutomaticRestorationWaitsForConsumerAndRespectsNewerCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for interrupted in [false, true] {
            board.clearContents()
            board.setString("Original", forType: .string)
            let transfer = PasteService.DeliveryClipboard(.ifPasteFails, board: board)
            XCTAssertTrue(transfer.stage("Dictation", forKeystroke: true))
            let result = await withCheckedContinuation { continuation in
                transfer.finish(.succeeded, text: "Dictation") { continuation.resume(returning: $0) }
                XCTAssertEqual(board.string(forType: .string), "Dictation")
                if interrupted {
                    board.clearContents()
                    board.setString("New copy", forType: .string)
                }
            }
            XCTAssertEqual(result, .succeeded)
            XCTAssertEqual(board.string(forType: .string), interrupted ? "New copy" : "Original")
        }
    }
}

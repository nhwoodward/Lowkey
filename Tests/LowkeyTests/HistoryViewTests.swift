import XCTest
@testable import Lowkey

final class HistoryViewTests: XCTestCase {
    @MainActor
    func testClearingHistoryDismissesTranscriptAndReplacement() async {
        let item = entry("Private text")
        var history = [item]
        let model = HistoryModel(hotkeyTitle: "Right Command") { history }
        model.openDetail(item.id)
        model.beginReplacement(for: item, heard: item.text, inDetail: true)
        model.hover(item.id, true)
        history.removeAll()
        model.reload()
        XCTAssertNil(model.selection)
        XCTAssertNil(model.hoveredID)
        XCTAssertNil(model.detail)
        XCTAssertNil(model.replacement)
    }

    @MainActor
    func testSearchAndKeyboardSelectionUseVisibleResultsOnly() async {
        let first = entry("Shopping list")
        let second = entry("Café near the park")
        let model = HistoryModel(hotkeyTitle: "Right Command") { [first, second] }
        model.selection = first.id
        model.query = "  CAFE "
        XCTAssertNil(model.selectedItem)
        model.focusList(selectingFirst: true)
        XCTAssertEqual(model.selectedItem, second)
        model.query = "Missing"
        model.focusList(selectingFirst: true)
        XCTAssertNil(model.selectedItem)
    }

    @MainActor
    func testPasteIsBlockedWhileBusyAndNeverQueuedForAnotherApp() async {
        let item = entry("Private text")
        let model = HistoryModel(hotkeyTitle: "Right Command") { [item] }
        var delivered: [HistoryItem] = []
        model.onPaste = { delivered.append($0) }
        model.busy = true
        model.paste(item)
        model.busy = false
        XCTAssertTrue(delivered.isEmpty)
        model.paste(item)
        XCTAssertEqual(delivered, [item])
    }

    private func entry(_ text: String) -> HistoryItem {
        HistoryItem(id: UUID(), text: text, createdAt: Date(), duration: 3, language: "en")
    }
}

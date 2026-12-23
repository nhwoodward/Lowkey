import XCTest
@testable import Lowkey

final class PreferencesTests: XCTestCase {
    func testUnreadablePreferencesSurviveLaunchAndExplicitChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.json")
        let malformed = Data(#"{"clipboardBehavior":"never","threads":"broken"}"#.utf8)
        try malformed.write(to: url)
        XCTAssertThrowsError(try Config.load(from: url))
        XCTAssertEqual(try Data(contentsOf: url), malformed)
        let launch = Config.forLaunch(from: url)
        XCTAssertTrue(launch.recovering)
        XCTAssertEqual(launch.config.clipboardBehavior, .never)
        XCTAssertEqual(try Data(contentsOf: url), malformed)
        var config = launch.config
        config.hotkey = .rightOption
        try config.save(to: url)
        try config.save(to: url)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let backups = files.filter { $0.lastPathComponent.hasPrefix("config-recovery-") }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(backups.first)), malformed)
        XCTAssertEqual(try Config.load(from: url).hotkey, .rightOption)
        XCTAssertEqual(try Config.load(from: url).clipboardBehavior, .never)
    }

    func testFirstLaunchCreatesPreferencesAndKeepsPastePolicy() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("config.json")
        let launch = Config.forLaunch(from: url)
        XCTAssertFalse(launch.recovering)
        var config = launch.config
        XCTAssertEqual(config.clipboardBehavior, .ifPasteFails)
        config.clipboardBehavior = .never
        try config.save(to: url)
        XCTAssertEqual(try Config.load(from: url).clipboardBehavior, .never)
        XCTAssertThrowsError(try config.save(to: folder))
    }
}

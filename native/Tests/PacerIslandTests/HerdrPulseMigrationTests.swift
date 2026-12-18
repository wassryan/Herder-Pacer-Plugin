import Foundation
import XCTest
@testable import PacerIsland

final class HerdrPulseMigrationTests: XCTestCase {
    func testCopiesOnlyPreferencesAndHistoryOnce() throws {
        let files = FileManager.default
        let name = "migration-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = files.temporaryDirectory.appendingPathComponent(name)
        let old = root.appendingPathComponent("CodexPacerIsland")
        let new = root.appendingPathComponent("HerdrPulse")
        defer {
            defaults.removePersistentDomain(forName: name)
            defaults.removePersistentDomain(forName: name + "-old")
            try? files.removeItem(at: root)
        }
        try files.createDirectory(at: old.appendingPathComponent("CurrentCycle"), withIntermediateDirectories: true)
        try files.createDirectory(at: new, withIntermediateDirectories: true)
        for file in ["CurrentCycle/sample", "instance.lock", "completion-dismissals-v1.json"] {
            try Data([1]).write(to: old.appendingPathComponent(file))
        }
        try Data([2]).write(to: new.appendingPathComponent("completion-dismissals-v1.json"))
        defaults.setPersistentDomain(["hideProjects": true, "monitorSSH": true, "providerModule.codex": "disabled",
                                      "SUFeedURL": "legacy", "pendingUpdate": "legacy", "unrelated": true], forName: name + "-old")
        defaults.set(false, forKey: "monitorSSH")
        HerdrPulseMigration.run(defaults: defaults, directory: new, legacyDomain: name + "-old")
        XCTAssertTrue(defaults.bool(forKey: "hideProjects"))
        XCTAssertFalse(defaults.bool(forKey: "monitorSSH"))
        XCTAssertEqual(defaults.string(forKey: "providerModule.codex"), "disabled")
        for key in ["SUFeedURL", "pendingUpdate", "unrelated"] { XCTAssertNil(defaults.object(forKey: key)) }
        XCTAssertFalse(files.fileExists(atPath: new.appendingPathComponent("instance.lock").path))
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("CurrentCycle/sample")), Data([1]))
        XCTAssertEqual(try Data(contentsOf: new.appendingPathComponent("completion-dismissals-v1.json")), Data([2]))
        defaults.removeObject(forKey: "hideProjects")
        try files.removeItem(at: new.appendingPathComponent("CurrentCycle"))
        HerdrPulseMigration.run(defaults: defaults, directory: new, legacyDomain: name + "-old")
        XCTAssertNil(defaults.object(forKey: "hideProjects"))
        XCTAssertFalse(files.fileExists(atPath: new.appendingPathComponent("CurrentCycle").path))
        XCTAssertTrue(files.fileExists(atPath: old.appendingPathComponent("CurrentCycle/sample").path))
    }
}

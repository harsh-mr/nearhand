import CoreGraphics
import XCTest
@testable import NearhandCore

private final class MockInputPoster: InputPosting, @unchecked Sendable {
    var clicks: [(point: CGPoint, doubleClick: Bool, rightClick: Bool)] = []
    var combos: [KeyCombo] = []
    var typedTexts: [String] = []
    var scrolls: [(ScrollDirection, Int32)] = []

    func click(at point: CGPoint, doubleClick: Bool, rightClick: Bool) {
        clicks.append((point, doubleClick, rightClick))
    }

    func pressKeyCombo(_ combo: KeyCombo) {
        combos.append(combo)
    }

    func typeText(_ text: String) {
        typedTexts.append(text)
    }

    func scroll(direction: ScrollDirection, lines: Int32) {
        scrolls.append((direction, lines))
    }
}

final class ComputerUseTests: XCTestCase {
    func testWebAccessibilityWakeFlagDetection() {
        XCTAssertEqual(WebAccessibilityWaker.wakeFlag(bundleID: "com.google.Chrome", bundleURL: nil), "AXEnhancedUserInterface")
        XCTAssertEqual(WebAccessibilityWaker.wakeFlag(bundleID: "com.google.Chrome.beta", bundleURL: nil), "AXEnhancedUserInterface")
        XCTAssertEqual(WebAccessibilityWaker.wakeFlag(bundleID: "company.thebrowser.Browser", bundleURL: nil), "AXEnhancedUserInterface")
        XCTAssertEqual(WebAccessibilityWaker.wakeFlag(bundleID: "com.brave.Browser", bundleURL: nil), "AXEnhancedUserInterface")
        XCTAssertNil(WebAccessibilityWaker.wakeFlag(bundleID: "com.apple.Safari", bundleURL: nil))
        XCTAssertNil(WebAccessibilityWaker.wakeFlag(bundleID: "com.apple.TextEdit", bundleURL: URL(fileURLWithPath: "/System/Applications/TextEdit.app")))
    }

    func testPointingIntentParser() {
        XCTAssertEqual(PointingIntentParser.parse("click this"), .click)
        XCTAssertEqual(PointingIntentParser.parse("tap here"), .click)
        XCTAssertEqual(PointingIntentParser.parse("press this button"), .click)
        XCTAssertEqual(PointingIntentParser.parse("what is this"), .describe)
        XCTAssertEqual(PointingIntentParser.parse("what am I pointing at?"), .describe)
        XCTAssertEqual(PointingIntentParser.parse("explain what is under my mouse"), .describe)
        XCTAssertNil(PointingIntentParser.parse("click this email"))
        XCTAssertNil(PointingIntentParser.parse("find my receipt"))
    }

    func testKeyComboParsing() {
        let cmdShiftP = KeyCombo.parse("cmd+shift+p")
        XCTAssertEqual(cmdShiftP?.modifiers, ["command", "shift"])
        XCTAssertEqual(cmdShiftP?.key, "p")
        XCTAssertEqual(cmdShiftP?.displayName, "⇧⌘P")

        let ret = KeyCombo.parse("return")
        XCTAssertEqual(ret?.modifiers, [])
        XCTAssertEqual(ret?.key, "return")

        let ctrlOptTab = KeyCombo.parse("ctrl+option+tab")
        XCTAssertEqual(ctrlOptTab?.modifiers, ["control", "option"])
        XCTAssertEqual(ctrlOptTab?.key, "tab")

        XCTAssertNil(KeyCombo.parse("unknownmod+x"))
        XCTAssertNil(KeyCombo.parse(""))
    }

    func testUITreeMatcherAndOCRCoordinateConversion() {
        let elements = [
            UIElementNode(id: "e1", role: "AXStaticText", label: "Save draft note", isInteractive: false),
            UIElementNode(id: "e2", role: "AXButton", label: "Save", frame: CGRect(x: 100, y: 200, width: 80, height: 30), isEnabled: true),
            UIElementNode(id: "e3", role: "AXButton", label: "Disabled Save", frame: CGRect(x: 10, y: 10, width: 80, height: 30), isEnabled: false),
            UIElementNode(id: "e4", role: "AXTextField", label: "Search flights", frame: CGRect(x: 300, y: 50, width: 200, height: 28), isEnabled: true),
        ]

        XCTAssertEqual(UITreeMatcher.findBest(query: "Save", in: elements)?.id, "e2")
        XCTAssertEqual(UITreeMatcher.findBest(query: "flight", in: elements)?.id, "e4")
        XCTAssertNil(UITreeMatcher.findBest(query: "Disabled Save", in: elements))

        let regions = [
            OCRRegion(text: "Continue", confidence: 0.99, normalizedBounds: CGRect(x: 0.4, y: 0.1, width: 0.2, height: 0.1)),
        ]
        // midX = 0.5, midY = 0.15 -> Quartz y = (1 - 0.15) * 1000 = 850
        let point = UITreeMatcher.matchOCR(query: "continue", regions: regions, displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(point?.x ?? -1, 500, accuracy: 0.5)
        XCTAssertEqual(point?.y ?? -1, 850, accuracy: 0.5)
    }

    func testComputerUseSafetyGatePolicies() {
        // Hard blocks
        XCTAssertEqual(
            ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: "Next", doubleClick: false, rightClick: false), targetBundleID: "com.1password.1password", policy: .allowRoutine),
            .deny(reason: "Blocked protected app (com.1password.1password).")
        )
        XCTAssertEqual(
            ComputerUseSafety.evaluate(action: .typeText(text: "hello", targetElementID: "e1", pressReturn: false), targetBundleID: "com.apple.Safari", isSecureField: true, policy: .allowRoutine),
            .deny(reason: "Blocked inside a password or protected field.")
        )
        if case .deny = ComputerUseSafety.evaluate(action: .openURL("javascript:alert(1)"), targetBundleID: "com.apple.Safari", policy: .allowRoutine) {} else {
            XCTFail("Expected javascript: URL denial")
        }
        if case .deny = ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: "Next", doubleClick: false, rightClick: false), targetBundleID: "com.apple.Safari", policy: .showOnly) {} else {
            XCTFail("Expected showOnly denial")
        }

        // Sensitive buttons always confirm even under allowRoutine
        for label in ["Send", "Pay $49", "Delete Account", "Submit Order"] {
            if case .confirm = ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: label, doubleClick: false, rightClick: false), targetBundleID: "com.apple.Safari", policy: .allowRoutine) {} else {
                XCTFail("Expected confirm for sensitive label '\(label)'")
            }
        }

        // Secrets inside typeText always confirm
        if case .confirm = ComputerUseSafety.evaluate(action: .typeText(text: "sk-proj-1234567890abcdefghijklmnop", targetElementID: nil, pressReturn: false), targetBundleID: "com.apple.Safari", policy: .allowRoutine) {} else {
            XCTFail("Expected confirm for secret in typeText")
        }

        // https URL confirms
        if case .confirm = ComputerUseSafety.evaluate(action: .openURL("https://example.com"), targetBundleID: "com.apple.Safari", policy: .allowRoutine) {} else {
            XCTFail("Expected confirm for https URL")
        }

        // Ask policy confirms unapproved apps, allows approved apps
        if case .confirm = ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: "Next", doubleClick: false, rightClick: false), targetBundleID: "com.apple.Safari", policy: .ask, approvedBundleIDs: []) {} else {
            XCTFail("Expected confirm for unapproved app under ask policy")
        }
        XCTAssertEqual(
            ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: "Next", doubleClick: false, rightClick: false), targetBundleID: "com.apple.Safari", policy: .ask, approvedBundleIDs: ["com.apple.Safari"]),
            .allow
        )
        XCTAssertEqual(
            ComputerUseSafety.evaluate(action: .clickElement(elementID: "e1", label: "Sidebar", doubleClick: false, rightClick: false), targetBundleID: "com.apple.Safari", policy: .allowRoutine),
            .allow
        )
    }

    func testComputerUseHandsPosterAndVerifyChange() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("nearhand-cu-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let poster = MockInputPoster()
        let hands = ComputerUseHands(poster: poster, auditLog: ControlAuditLog(fileURL: dir.appendingPathComponent("audit.jsonl")))

        let node = UIElementNode(id: "e1", role: "AXButton", label: "Next", frame: CGRect(x: 100, y: 200, width: 60, height: 30))
        hands.click(node: node)
        XCTAssertEqual(poster.clicks.count, 1)
        XCTAssertEqual(poster.clicks[0].point.x, 130)
        XCTAssertEqual(poster.clicks[0].point.y, 215)

        hands.type(text: "BLR to DEL", pressReturn: true)
        XCTAssertEqual(poster.typedTexts, ["BLR to DEL"])
        XCTAssertEqual(poster.combos.last?.key, "return")

        let before = ScreenUIState(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Step 1", elements: [node])
        let afterSame = ScreenUIState(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Step 1", elements: [node])
        let afterChanged = ScreenUIState(appName: "Safari", bundleID: "com.apple.Safari", windowTitle: "Step 2", elements: [])

        XCTAssertFalse(hands.verifyChange(before: before, after: afterSame))
        XCTAssertTrue(hands.verifyChange(before: before, after: afterChanged))
    }
}

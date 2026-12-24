import CoreGraphics
import Foundation
@testable import NearhandCore
import XCTest

final class AppControlTests: XCTestCase {
    func testWindowTileMathSplitsScreenAccurately() {
        let screen = CGRect(x: 0, y: 25, width: 1440, height: 875)
        let left = WindowTileLayout.leftHalf.targetFrame(in: screen)
        let right = WindowTileLayout.rightHalf.targetFrame(in: screen)

        XCTAssertEqual(left, CGRect(x: 0, y: 25, width: 720, height: 875))
        XCTAssertEqual(right, CGRect(x: 720, y: 25, width: 720, height: 875))
        XCTAssertEqual(WindowTileLayout.maximize.targetFrame(in: screen), screen)
    }

    func testRouterMatchesSafeAndClosedMenuCommands() {
        let menus = [
            ClosedMenuCommand(menuPath: ["File"], title: "Export as PDF…", isEnabled: true),
            ClosedMenuCommand(menuPath: ["File"], title: "Delete All", isEnabled: true),
        ]
        XCTAssertEqual(AppControlRouter.parse("tile left"), .tileWindow(.leftHalf))
        XCTAssertEqual(AppControlRouter.parse("open Safari"), .openApp("Safari"))
        XCTAssertEqual(
            AppControlRouter.parse("export as pdf", availableMenus: menus),
            .pressMenuCommand(menuPath: ["File"], title: "Export as PDF…")
        )
    }

    func testSafetyGateDeniesBlockedAppsAndDestructiveCommands() {
        let engine = AppControlEngine()

        let blockedApp = engine.plan(request: "tile left", targetBundleID: "com.1password.1password")
        if case .deny = blockedApp.safety {} else { XCTFail("Expected deny for 1Password") }

        let secureField = engine.plan(request: "paste", targetBundleID: "com.apple.Safari", isSecureField: true)
        if case .deny = secureField.safety {} else { XCTFail("Expected deny inside secure field") }

        let destructive = engine.plan(request: "sudo rm -rf /")
        if case .deny = destructive.safety {} else { XCTFail("Expected deny for destructive shell string") }

        let protectedLaunch = engine.plan(request: "open Keychain Access")
        if case .deny = protectedLaunch.safety {} else { XCTFail("Expected deny launching Keychain Access") }

        let riskyShortcut = engine.plan(request: "quit app")
        if case .confirm = riskyShortcut.safety {} else { XCTFail("Expected confirm for quit app") }

        let safeTile = engine.plan(request: "tile right", targetBundleID: "com.apple.Safari")
        XCTAssertEqual(safeTile.safety, .allow)
    }

    func testAuditLogWritesAndReadsJSONL() {
        let tempLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("nearhand-audit-\(UUID().uuidString).jsonl")
        defer { try? FileManager.default.removeItem(at: tempLog) }

        let log = ControlAuditLog(fileURL: tempLog)
        log.record(ControlAuditEntry(request: "tile left", actionSummary: "Tile Left Half", targetApp: "Safari", outcome: "Tiled Safari"))
        log.record(ControlAuditEntry(request: "open 1Password", actionSummary: "Open 1Password", targetApp: "Finder", outcome: "denied"))

        let recent = log.recent(limit: 10)
        XCTAssertEqual(recent.count, 2)
        XCTAssertEqual(recent.first?.request, "open 1Password")
    }
}

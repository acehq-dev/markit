import XCTest

/// Fingers on the demo page.
final class TouchTests: XCTestCase {
  private let app = XCUIApplication()

  override func setUp() {
    continueAfterFailure = false
    app.launch()
    XCTAssertTrue(text("Some bold").waitForExistence(timeout: 20))
  }

  private func text(_ start: String) -> XCUIElement {
    app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", start)).firstMatch
  }

  private func point(_ element: XCUIElement, _ x: CGFloat, _ y: CGFloat) -> XCUICoordinate {
    element.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x < 0 ? element.frame.width + x : x, dy: y))
  }

  private func shot(_ name: String) {
    let shot = XCTAttachment(screenshot: app.screenshot())
    shot.name = name
    shot.lifetime = .keepAlways
    add(shot)
  }

  func testALinkOpens() {
    point(text("Some bold"), -30, 12).tap()
    XCTAssertTrue(app.staticTexts["https://example.com"].waitForExistence(timeout: 5))
  }

  func testATaskBoxIsTicked() {
    point(text("• ☐ open"), 21, 12).tap()
    XCTAssertTrue(app.staticTexts["task 0 true"].waitForExistence(timeout: 5))
  }

  func testCodeIsCopied() {
    app.buttons["Copy code"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 2))
  }

  func testAWordIsSelectedAndTheMenuCopiesIt() {
    point(text("Some bold"), 60, 12).press(forDuration: 1)
    shot("selected")
    XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5))
    app.menuItems["Copy"].tap()
    // Elsewhere, the selection goes.
    app.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.95)).tap()
    shot("cleared")
  }

  func testDraggingOnSelectsMore() {
    point(text("Some bold"), 60, 12).press(forDuration: 1, thenDragTo: point(text("Some bold"), 200, 36))
    shot("dragged")
    XCTAssertTrue(app.menuItems["Copy"].waitForExistence(timeout: 5))
  }

  func testWideCodeScrollsSideways() {
    let code = text("const a = 1")
    let before = code.screenshot().pngRepresentation
    let page = text("Some bold").frame
    point(code, -40, 30).press(forDuration: 0.05, thenDragTo: point(code, 20, 30))
    shot("sideways")
    XCTAssertNotEqual(code.screenshot().pngRepresentation, before)
    XCTAssertEqual(text("Some bold").frame, page, "the page stays where it was")
  }
}

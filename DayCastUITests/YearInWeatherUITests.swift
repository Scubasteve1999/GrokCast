import XCTest

/// "Your 2026 in weather" recap: the entries (More hub on iPhone, Settings, which is
/// the only way in on regular-width iPad) and the Share button. Write it with Grok is
/// only checked for presence, since UI tests launch as Pro; the reply itself needs a
/// live Grok call and is left to a manual check.
final class YearInWeatherUITests: DayCastUITestCase {
  private var recapRoot: XCUIElement {
    app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@", "daycast.yearInWeather.root"))
      .firstMatch
  }

  /// These tests navigate with the iPhone compact tab bar and the More hub.
  /// Regular-width iPad uses the sidebar tab bar instead, so they skip there;
  /// check iPad by hand.
  private func skipUnlessCompactTabBar() throws {
    try XCTSkipUnless(
      app.buttons[Tab.today.identifier].waitForExistence(timeout: 12),
      "Compact tab bar not present (regular-width iPad); iPhone-only navigation")
  }

  private func assertRecapLoaded(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertTrue(
      recapRoot.waitForExistence(timeout: 10), "Recap screen did not open", file: file, line: line)
    let share = app.buttons["Share"]
    XCTAssertTrue(
      share.waitForExistence(timeout: 30),
      "Recap did not load its data and show Share", file: file, line: line)
    XCTAssertTrue(
      app.staticTexts["Your year in a few lines"].waitForExistence(timeout: 5),
      "Recap summary card missing", file: file, line: line)
  }

  func testMoreHubOpensRecapWithShare() throws {
    try skipUnlessCompactTabBar()
    XCTAssertTrue(waitForTabBar())
    openTab(.more)
    let row = app.buttons["daycast.moreHub.yearInWeather"]
    XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing recap row in the More hub")
    for _ in 0..<3 {
      guard waitForHittable(row) else { break }
      row.tap()
      if recapRoot.waitForExistence(timeout: 4) { break }
    }
    assertRecapLoaded()
  }

  func testSettingsOpensRecapWithShare() throws {
    try skipUnlessCompactTabBar()
    XCTAssertTrue(waitForTabBar())
    openMoreHubThen(.settings)
    let row = app.buttons["daycast.settings.yearInWeather"]
    XCTAssertTrue(row.waitForExistence(timeout: 5), "Missing recap row in Settings")
    for _ in 0..<6 where !row.isHittable {
      app.swipeUp()
    }
    row.tap()
    assertRecapLoaded()
  }
}

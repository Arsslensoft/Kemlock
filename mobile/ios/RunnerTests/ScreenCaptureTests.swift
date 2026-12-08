import Flutter
import UIKit
import XCTest

@testable import Runner

private final class FakeScreen: CaptureSource {
  var isCaptured = false
}

/// The screen side of `lib/platform/screen_capture.dart`: what it answers, and what it tells Dart when
/// iOS says the capture started or stopped.
final class ScreenCaptureTests: XCTestCase {
  func testAnswersWhetherTheScreenIsCaptured() {
    let screen = FakeScreen()
    let capture = ScreenCapture(source: { screen }, announce: { _ in }, center: NotificationCenter())

    XCTAssertFalse(capture.isCaptured)
    screen.isCaptured = true
    XCTAssertTrue(capture.isCaptured)
  }

  func testIsNotCapturedWithoutAScreen() {
    XCTAssertFalse(ScreenCapture(source: { nil }, announce: { _ in }, center: NotificationCenter()).isCaptured)
  }

  func testAnswersTheChannelCall() {
    let screen = FakeScreen()
    screen.isCaptured = true
    let capture = ScreenCapture(source: { screen }, announce: { _ in }, center: NotificationCenter())
    var answer: Any?
    var unknown: Any?

    capture.handle(FlutterMethodCall(methodName: "isCaptured", arguments: nil)) { answer = $0 }
    capture.handle(FlutterMethodCall(methodName: "other", arguments: nil)) { unknown = $0 }

    XCTAssertEqual(answer as? Bool, true)
    XCTAssertTrue((unknown as AnyObject?) === FlutterMethodNotImplemented)
  }

  func testTellsDartTheStateEachTimeItChanges() {
    let screen = FakeScreen()
    var told: [Bool] = []
    let capture = ScreenCapture(source: { screen }, announce: { told.append($0) }, center: NotificationCenter())

    screen.isCaptured = true
    capture.changed()
    screen.isCaptured = false
    capture.changed()

    XCTAssertEqual(told, [true, false])
  }

  func testListensForTheSystemsNotice() {
    let screen = FakeScreen()
    let center = NotificationCenter()
    let heard = expectation(description: "announced")
    var told: [Bool] = []
    let capture = ScreenCapture(source: { screen }, announce: { told.append($0); heard.fulfill() }, center: center)

    screen.isCaptured = true
    center.post(name: UIScreen.capturedDidChangeNotification, object: nil)

    waitForExpectations(timeout: 2)
    XCTAssertEqual(told, [true])
    withExtendedLifetime(capture) {}
  }
}

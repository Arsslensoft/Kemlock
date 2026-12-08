import Flutter
import UIKit

/// What ScreenCapture reads: the screen, or one the tests say is being recorded.
protocol CaptureSource: AnyObject {
  var isCaptured: Bool { get }
}

extension UIScreen: CaptureSource {}

/// The phone's side of `com.kemlock.app/capture` (lib/platform/screen_capture.dart): whether the
/// screen is being recorded or mirrored (a screen recording, AirPlay, a cable to a display), which iOS
/// says through `UIScreen.isCaptured` and tells with `capturedDidChangeNotification`. Dart covers the
/// app while it is. The notification calls `changed` on the channel with the new state.
///
/// iOS has no way for an app to stop a screenshot, only `userDidTakeScreenshotNotification` after it
/// was taken; nothing here pretends to prevent one.
final class ScreenCapture {
  private static var shared: ScreenCapture?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "com.kemlock.app/capture", binaryMessenger: registrar.messenger())
    let capture = ScreenCapture(
      source: { ScreenCapture.currentScreen() },
      announce: { captured in channel.invokeMethod("changed", arguments: captured) }
    )
    channel.setMethodCallHandler { call, result in capture.handle(call, result: result) }
    shared = capture
  }

  /// The screen of the first window scene; nil before there is one.
  private static func currentScreen() -> UIScreen? {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
  }

  private let source: () -> CaptureSource?
  private let announce: (Bool) -> Void
  private var observer: NSObjectProtocol?

  init(source: @escaping () -> CaptureSource?, announce: @escaping (Bool) -> Void, center: NotificationCenter = .default) {
    self.source = source
    self.announce = announce
    observer = center.addObserver(forName: UIScreen.capturedDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      self?.changed()
    }
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }

  /// Whether the screen is captured now; false when there is no screen yet.
  var isCaptured: Bool { source()?.isCaptured ?? false }

  /// Tells Dart the state, after the notification.
  func changed() {
    announce(isCaptured)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isCaptured": result(isCaptured)
    default: result(FlutterMethodNotImplemented)
    }
  }
}

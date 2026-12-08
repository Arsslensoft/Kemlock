import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the screen is being recorded or mirrored (iOS), `com.kemlock.app/capture`: iOS says when
/// the screen is captured (a screen recording, AirPlay or a cable to a display), and the app covers
/// itself while it is, so a recording holds no code or password.
///
/// What this cannot do is stop a screenshot: iOS offers no way for an app to prevent one, only a
/// notice after it was taken, which comes too late to hide what it holds. Android keeps its windows
/// out of screenshots and recordings with `FLAG_SECURE`; on iOS the app can only cover itself while a
/// recording or mirror runs, and in the app switcher (`AppDelegate.coverCodes`).
abstract interface class ScreenCapture {
  /// Whether the screen is captured now.
  Future<bool> isCaptured();

  /// Each change of it, as it happens.
  Stream<bool> get changes;
}

/// [ScreenCapture] over the app's method channel; the native side calls `changed` with the new state.
class ChannelScreenCapture implements ScreenCapture {
  ChannelScreenCapture() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'changed' && call.arguments is bool) _changes.add(call.arguments as bool);
    });
  }

  static const _channel = MethodChannel('com.kemlock.app/capture');
  final _changes = StreamController<bool>.broadcast();

  @override
  Future<bool> isCaptured() async {
    try {
      return await _channel.invokeMethod<bool>('isCaptured') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Stream<bool> get changes => _changes.stream;
}

/// A phone with nothing to cover: Android's windows are kept out of recordings already.
class NoScreenCapture implements ScreenCapture {
  const NoScreenCapture();

  @override
  Future<bool> isCaptured() async => false;

  @override
  Stream<bool> get changes => const Stream.empty();
}

/// The phone's screen capture; tests put a fake in its place.
final screenCaptureProvider = Provider<ScreenCapture>(
  (ref) => defaultTargetPlatform == TargetPlatform.iOS ? ChannelScreenCapture() : const NoScreenCapture(),
);

/// Whether the screen is captured, now and as it changes.
final screenCapturedProvider = StreamProvider<bool>((ref) async* {
  final capture = ref.watch(screenCaptureProvider);
  // Subscribed before the first read, so a change between the two isn't missed
  final changes = StreamController<bool>();
  final subscription = capture.changes.listen(changes.add);
  ref.onDispose(() {
    unawaited(subscription.cancel());
    unawaited(changes.close());
  });
  yield await capture.isCaptured();
  yield* changes.stream;
});

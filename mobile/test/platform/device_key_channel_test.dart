// The Android device key channel as the app runs it, checked in the source: a JVM unit test has no main looper for
// the handler to answer on, and `DeviceKeyFormatTest` tries `reply` alone, which passes with the handler not using it.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _app = 'android/app/src/main/kotlin/com/arsslensoft/klavidor';
const _name = 'com.kemlock.app/device_keys';

void main() {
  final source = File('$_app/devicekeys/DeviceKeyChannel.kt').readAsStringSync();
  final handler = source.substring(source.indexOf('class DeviceKeyChannel('));

  test('work that gives nothing back, a delete or a reset, is answered with what the channel can send', () {
    // Both give Kotlin's `Unit`, which the channel's codec can't send: it takes the app down
    expect(handler, contains('if (call.method == "deleteAll") return background(result) { DeviceKeystore.deleteAll() }'));
    expect(handler, contains('"delete" -> background(result) { DeviceKeystore.delete(tag) }'));
    // And the one answer `background` sends goes through `reply`, which makes `Unit` null
    final background = handler.substring(handler.indexOf('private fun background('));
    expect(background, contains('result.success(DeviceKeyFormat.reply(answer))'));
    expect(RegExp(r'result\.success\(').allMatches(background), hasLength(1));
  });

  test('the engine sets the channel up under the name the app calls', () {
    expect(File('$_app/engine/KemlockEngine.kt').readAsStringSync(), contains('DeviceKeyChannel(engine.dartExecutor.binaryMessenger)'));
    expect(handler, contains('MethodChannel(messenger, "$_name")'));
    expect(File('lib/platform/device_keys.dart').readAsStringSync(), contains("MethodChannel('$_name')"));
  });
}

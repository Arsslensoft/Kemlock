import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/capture_shield.dart';
import 'package:kemlock/platform/screen_capture.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

class _FakeCapture implements ScreenCapture {
  _FakeCapture({this.captured = false});

  bool captured;
  final _changes = StreamController<bool>.broadcast();

  void change(bool value) {
    captured = value;
    _changes.add(value);
  }

  @override
  Future<bool> isCaptured() async => captured;

  @override
  Stream<bool> get changes => _changes.stream;
}

// iOS: the app covers itself while the screen is recorded or mirrored
void main() {
  Future<void> show(WidgetTester tester, _FakeCapture capture) => pumpScreen(
    tester,
    const CaptureShield(child: Scaffold(body: Text('123456'))),
    overrides: [screenCaptureProvider.overrideWithValue(capture)],
  );

  testWidgets('shows the app while the screen is not captured', (tester) async {
    await show(tester, _FakeCapture());
    await tester.pump();

    expect(find.text('123456'), findsOneWidget);
    expect(find.byKey(const ValueKey('capture-shield')), findsNothing);
  });

  testWidgets('covers the app when the screen is already being recorded', (tester) async {
    await show(tester, _FakeCapture(captured: true));
    await tester.pump();

    expect(find.byKey(const ValueKey('capture-shield')), findsOneWidget);
    expect(find.text(t('capture.hidden.title')), findsOneWidget);
    expect(find.text(t('capture.hidden.body')), findsOneWidget);
    // Kept under the cover, out of reach of taps and the screen reader
    expect(find.text('123456'), findsOneWidget);
    expect(find.ancestor(of: find.text('123456'), matching: find.byType(IgnorePointer)), findsWidgets);
    expect(find.ancestor(of: find.text('123456'), matching: find.byType(ExcludeSemantics)), findsWidgets);
  });

  testWidgets('covers the app when a recording starts, and shows it again when it stops', (tester) async {
    final capture = _FakeCapture();
    await show(tester, capture);
    await tester.pump();

    // The change goes through two streams before the provider holds it, so the pump that comes
    // with a duration runs those microtasks first and then builds the frame
    capture.change(true);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const ValueKey('capture-shield')), findsOneWidget);

    capture.change(false);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const ValueKey('capture-shield')), findsNothing);
    expect(find.text('123456'), findsOneWidget);
  });

  test('a phone with nothing to cover says it is never captured', () async {
    expect(await const NoScreenCapture().isCaptured(), isFalse);
    expect(await const NoScreenCapture().changes.isEmpty, isTrue);
  });
}

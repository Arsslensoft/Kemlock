import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

const _password = 'kT9#vq2L-wPz8!mR4xQs';

void main() {
  /// Whether the painter has the text: the [Text] that lays it out is then hidden.
  bool rolling(WidgetTester tester) =>
      !tester.widget<Visibility>(find.descendant(of: find.byType(RollingText), matching: find.byType(Visibility))).visible;

  /// A rolling text that shows what [value] holds: its text, and the count that makes it roll.
  Future<void> show(WidgetTester tester, ValueNotifier<(String, int)> value, {bool reducedMotion = false}) async {
    addTearDown(value.dispose);
    await pumpOnPage(
      tester,
      ValueListenableBuilder<(String, int)>(
        valueListenable: value,
        builder: (context, shown, _) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [RollingText(text: shown.$1, roll: shown.$2)],
        ),
      ),
      center: false,
      reducedMotion: reducedMotion,
      effects: EffectsMode.running,
    );
  }

  test('a whole text takes no longer than 900 ms, and a short one keeps the step of the code digits', () {
    expect(RollingText.delayOf(1, 4), RollingText.stagger);
    for (final count in [1, 8, 20, 64, 200]) {
      expect(RollingText.delayOf(count - 1, count) + RollingText.each, lessThanOrEqualTo(RollingText.longest), reason: '$count');
    }
  });

  testWidgets('rolls in when first shown, without moving what is round it', (tester) async {
    await show(tester, ValueNotifier((_password, 0)));
    expect(rolling(tester), isTrue);
    final size = tester.getSize(find.byType(RollingText));
    await tester.pump(const Duration(milliseconds: 300));
    expect(rolling(tester), isTrue);

    await tester.pumpAndSettle();
    expect(rolling(tester), isFalse);
    expect(tester.getSize(find.byType(RollingText)), size);
    expect(find.text(_password), findsOneWidget);
  });

  testWidgets('shows another text at once, and rolls it only when told to', (tester) async {
    final value = ValueNotifier((_password, 0));
    await show(tester, value);
    await tester.pumpAndSettle();

    // A slider's step
    value.value = ('${_password}a', 0);
    await tester.pump();
    expect(rolling(tester), isFalse);

    // Again
    value.value = ('another-password', 1);
    await tester.pump();
    expect(rolling(tester), isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    // A step of the slider during a roll ends it
    value.value = ('another-passwor', 1);
    await tester.pump();
    expect(rolling(tester), isFalse);
  });

  testWidgets('rolls a text that arrives where there was none', (tester) async {
    final value = ValueNotifier(('', 0));
    await show(tester, value);
    expect(rolling(tester), isFalse);

    value.value = (_password, 0);
    await tester.pump();
    expect(rolling(tester), isTrue);
    await tester.pumpAndSettle();
    expect(rolling(tester), isFalse);
  });

  testWidgets('shows the text at once under reduced motion', (tester) async {
    final value = ValueNotifier((_password, 0));
    await show(tester, value, reducedMotion: true);
    expect(rolling(tester), isFalse);

    value.value = ('another-password', 1);
    await tester.pump();
    expect(rolling(tester), isFalse);
  });
}

// A switch's row is worked by a tap anywhere on it, not on the knob alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

void main() {
  testWidgets('a tap on the words of a switch row switches it', (tester) async {
    var on = false;
    await pumpScreen(
      tester,
      Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => GroupRow(
            primary: 'Lock when hidden',
            control: AppSwitch(value: on, onChanged: (value) => setState(() => on = value)),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Lock when hidden'));
    await tester.pumpAndSettle();
    expect(on, isTrue);

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(on, isFalse, reason: 'the knob switches once, not twice');
  });
}

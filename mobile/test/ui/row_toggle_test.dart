// A switch's row is worked by a tap anywhere on it, not on the knob alone.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/pgp/encrypt_sheet.dart' show PgpSwitchRow;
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

  testWidgets('so does a tap on a row whose switch is wrapped in its label, and on the encrypt sheet’s own rows', (tester) async {
    var named = false;
    var option = false;
    await pumpScreen(
      tester,
      Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              GroupRow(
                primary: 'Capital letters',
                control: Semantics(
                  label: 'Capital letters',
                  child: AppSwitch(value: named, onChanged: (value) => setState(() => named = value)),
                ),
              ),
              PgpSwitchRow(primary: 'Sign the message', value: option, onChanged: (value) => setState(() => option = value)),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.text('Capital letters'));
    await tester.tap(find.text('Sign the message'));
    await tester.pumpAndSettle();

    expect(named, isTrue);
    expect(option, isTrue);
  });
}

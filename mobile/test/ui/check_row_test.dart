import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, CheckRow row) => tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 300, child: row),
      ),
    ),
  );

  testWidgets('the box starts where the row does, level with the first line of the title', (tester) async {
    await pump(
      tester,
      CheckRow(value: true, onChanged: (_) {}, title: 'Include files', hint: 'A hint that is long enough for two lines here'),
    );

    final box = tester.getRect(find.byType(Checkbox));
    expect(box.left, 0);
    expect(box.width, 18);
    expect(box.center.dy, closeTo(tester.getCenter(find.text('Include files')).dy, 0.5));
    expect(tester.getTopLeft(find.text('Include files')).dx, 30);
    expect(tester.getTopLeft(find.textContaining('A hint')).dx, 30);
  });

  testWidgets('the whole row turns it on and off, and is tall enough for a finger', (tester) async {
    final changes = <bool>[];
    await pump(tester, CheckRow(value: false, onChanged: changes.add, title: 'Include files'));

    expect(tester.getSize(find.byType(CheckRow)).height, greaterThanOrEqualTo(48));
    await tester.tap(find.text('Include files'));
    await tester.tap(find.byType(Checkbox));
    expect(changes, [true, true]);
  });

  testWidgets('a row that cannot be changed takes no tap', (tester) async {
    await pump(tester, const CheckRow(value: true, onChanged: null, title: 'Include files'));

    await tester.tap(find.text('Include files'), warnIfMissed: false);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).onChanged, isNull);
  });

  testWidgets('is read as one checkbox with its title', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, CheckRow(value: true, onChanged: (_) {}, title: 'Include files'));

    expect(
      tester.getSemantics(find.text('Include files')),
      isSemantics(
        label: 'Include files',
        hasCheckedState: true,
        isChecked: true,
        hasEnabledState: true,
        isEnabled: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });
}

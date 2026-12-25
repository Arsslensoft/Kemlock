import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> pump(WidgetTester tester, List<Widget> children) => tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 200,
          child: SingleChildScrollView(child: SpacedColumn(spacing: 16, children: children)),
        ),
      ),
    ),
  );

  testWidgets('puts the space between the children that show something, and none around an empty one', (tester) async {
    await pump(tester, const [
      SizedBox.shrink(),
      SizedBox(key: ValueKey('first'), height: 10),
      SizedBox.shrink(),
      SizedBox.shrink(),
      SizedBox(key: ValueKey('second'), height: 20),
      SizedBox.shrink(),
    ]);

    expect(tester.getTopLeft(find.byKey(const ValueKey('first'))), Offset.zero);
    expect(tester.getTopLeft(find.byKey(const ValueKey('second'))), const Offset(0, 26));
    expect(tester.getSize(find.byKey(const ValueKey('second'))), const Size(200, 20), reason: 'each is as wide as the column');
    expect(tester.getSize(find.byType(SpacedColumn)), const Size(200, 46));
  });

  testWidgets('a child is hit where it is drawn', (tester) async {
    var taps = 0;
    await pump(tester, [
      const SizedBox(height: 10),
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox(key: ValueKey('target'), height: 20),
      ),
    ]);

    await tester.tapAt(const Offset(100, 12));
    expect(taps, 0, reason: 'the gap is not the child');
    await tester.tap(find.byKey(const ValueKey('target')));
    expect(taps, 1);
  });

  testWidgets('is empty when every child is', (tester) async {
    await pump(tester, const [SizedBox.shrink(), SizedBox.shrink()]);
    expect(tester.getSize(find.byType(SpacedColumn)).height, 0);
  });
}

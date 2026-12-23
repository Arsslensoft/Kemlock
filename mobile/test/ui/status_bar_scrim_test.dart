import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/shell_page.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

void main() {
  testWidgets('covers the status bar once the page has scrolled under it, and not before', (tester) async {
    tester.view.padding = const FakeViewPadding(top: 150);
    addTearDown(tester.view.reset);
    await pumpScreen(
      tester,
      Scaffold(
        body: ShellPage(children: [for (var i = 0; i < 60; i++) SizedBox(height: 40, child: Text('Row $i'))]),
      ),
    );
    double opacity() => tester.widget<AnimatedOpacity>(find.byKey(const ValueKey('status-bar-scrim'))).opacity;
    expect(opacity(), 0);

    await tester.drag(find.byType(Scrollable), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(tester.getSize(find.byKey(const ValueKey('status-bar-scrim'))).height, greaterThanOrEqualTo(150 / tester.view.devicePixelRatio));

    await tester.drag(find.byType(Scrollable), const Offset(0, 600));
    await tester.pumpAndSettle();
    expect(opacity(), 0);
  });
}

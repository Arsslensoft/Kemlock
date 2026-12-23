import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';
import '../flows/flow_kit.dart';

void main() {
  testWidgets('a form keeps its field on a phone held sideways with the keyboard open', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.reset);
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    await tester.pump(const Duration(seconds: 10));

    unawaited(
      showAppBottomSheet<void>(
        tester.element(find.byType(Scaffold).first),
        label: 'Form',
        builder: (_) => const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: 90),
            Flexible(child: SingleChildScrollView(child: TextField())),
            SizedBox(height: 70),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'typed');

    tester.view.physicalSize = const Size(800, 360);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(TextField).last).height, greaterThan(0));
    expect(find.text('typed'), findsOneWidget);
  });
}

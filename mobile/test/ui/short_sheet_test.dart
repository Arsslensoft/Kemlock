import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../features/export/transfer_harness.dart';
import '../flows/flow_kit.dart';
import '../helpers/app_harness.dart';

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

  testWidgets('a drag past the end of a long form goes on to the buttons, with room for larger text', (tester) async {
    await openSheet(
      tester,
      (context) => showAppBottomSheet<void>(
        context,
        label: 'Form',
        builder: (_) => const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(height: 90),
            Flexible(
              child: SingleChildScrollView(child: SizedBox(key: ValueKey('fields'), width: 200, height: 900)),
            ),
            SizedBox(key: ValueKey('buttons'), width: 200, height: 70),
          ],
        ),
      ),
    );
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.view.physicalSize = const Size(400, 420) * tester.view.devicePixelRatio;
    await tester.pumpAndSettle();

    // Twice the room for twice the text
    final fields = find.ancestor(of: find.byKey(const ValueKey('fields')), matching: find.byType(SingleChildScrollView)).first;
    expect(tester.getSize(fields).height, greaterThan(400));
    expect(tester.getRect(find.byKey(const ValueKey('buttons'))).bottom, greaterThan(420));

    // One long drag up, started on the fields
    await tester.dragFrom(const Offset(200, 300), const Offset(0, -2000));
    await tester.pumpAndSettle();

    expect(tester.getRect(find.byKey(const ValueKey('buttons'))).bottom, lessThanOrEqualTo(420));
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/test_app.dart';

// A segmented control of many options on a phone's width: each takes what its label needs, the row scrolls, and every option can be picked
void main() {
  Future<List<VaultFilter>> pump(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(390, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final picked = <VaultFilter>[];
    await pumpOnPage(
      tester,
      Builder(
        builder: (context) => SegmentedControl<VaultFilter>(
          options: [for (final filter in VaultFilter.values) SegmentOption(value: filter, label: context.t(filter.labelId))],
          value: VaultFilter.logins,
          onChanged: picked.add,
          semanticLabel: 'Filter',
          size: SegmentSize.small,
          scrollable: true,
        ),
      ),
      center: false,
    );
    return picked;
  }

  testWidgets('the options that do not fit scroll, none truncated, and a far one can be picked', (tester) async {
    final picked = await pump(tester);

    expect(tester.takeException(), isNull);
    // The row is wider than the screen, so it scrolls
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    for (final filter in VaultFilter.values) {
      expect(find.text(t(filter.labelId)), findsOneWidget, reason: filter.name);
    }

    await tester.ensureVisible(find.text(t(VaultFilter.values.last.labelId)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t(VaultFilter.values.last.labelId)));

    expect(picked, [VaultFilter.values.last]);
  });

  Future<void> pumpIcons(WidgetTester tester, double width, List<VaultFilter> picked) async {
    tester.view
      ..physicalSize = Size(width, 800)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpOnPage(
      tester,
      Builder(
        builder: (context) => SegmentedControl<VaultFilter>(
          options: [
            for (final filter in VaultFilter.values)
              SegmentOption(value: filter, label: context.t(filter.labelId), icon: Icon(filter.icon)),
          ],
          value: VaultFilter.logins,
          onChanged: picked.add,
          semanticLabel: 'Filter',
          size: SegmentSize.small,
          scrollable: true,
          iconsWhenTight: true,
        ),
      ),
      center: false,
    );
  }

  for (final width in [320.0, 390.0]) {
    testWidgets('names that do not fit $width px are icons, all in view, with their names kept', (tester) async {
      final semantics = tester.ensureSemantics();
      final picked = <VaultFilter>[];
      await pumpIcons(tester, width, picked);

      expect(tester.takeException(), isNull);
      for (final filter in VaultFilter.values) {
        expect(find.text(t(filter.labelId)), findsNothing, reason: filter.name);
        // Hidden from screen readers, which have the name already, so find.byTooltip doesn't see it
        expect(
          find.byWidgetPredicate((widget) => widget is Tooltip && widget.message == t(filter.labelId)),
          findsOneWidget,
          reason: filter.name,
        );
        expect(find.bySemanticsLabel(t(filter.labelId)), findsOneWidget, reason: filter.name);
        final icon = tester.getRect(find.byIcon(filter.icon));
        expect(icon.left >= 0 && icon.right <= width, isTrue, reason: '${filter.name}: $icon');
        await tester.tap(find.byIcon(filter.icon));
      }
      expect(picked, VaultFilter.values);
      semantics.dispose();
    });
  }

  testWidgets('names that fit are words, with no icon', (tester) async {
    await pumpIcons(tester, 1000, []);
    for (final filter in VaultFilter.values) {
      expect(find.text(t(filter.labelId)), findsOneWidget, reason: filter.name);
      expect(find.byIcon(filter.icon), findsNothing, reason: filter.name);
    }
  });
}

import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';
import 'flow_kit.dart';

/// The flows of `e2e/navigation.spec.ts`. The phone app has no address
/// bar: where the spec went to a URL, these send the app's router there,
/// and the tab bar marks the selected tab for screen readers as the web
/// app's links had `aria-current="page"`.
void main() {
  Future<TestApp> openVault(WidgetTester tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    return app;
  }

  testWidgets('sends the root to the Vault tab and the old recovery-code paths to Codes', (tester) async {
    final app = await openVault(tester);
    expect(location(app), '/vault');
    expect(tester.getSemantics(tab('nav.vault')), selected);

    await goTo(tester, app, '/settings');
    await goTo(tester, app, '/');
    expect(location(app), '/vault');

    await goTo(tester, app, '/codes');
    expect(location(app), '/accounts');
    expect(find.text(t('app.empty.otp.title')), findsOneWidget);
    expect(tester.getSemantics(tab('nav.codes')), selected);

    await goTo(tester, app, '/settings');
    await goTo(tester, app, '/backup');
    expect(location(app), '/accounts');
    expect(tester.getSemantics(tab('nav.codes')), selected);
  });

  testWidgets('opens a tab from its location and moves between tabs', (tester) async {
    final app = await openVault(tester);

    await goTo(tester, app, '/settings');
    expect(tester.getSemantics(tab('nav.settings')), selected);
    expect(tester.getSemantics(tab('nav.vault')), isNot(selected));

    await tapOn(tester, tab('nav.generator'));
    expect(location(app), '/generator');
    expect(tester.getSemantics(tab('nav.generator')), selected);
    expect(tester.getSemantics(tab('nav.settings')), isNot(selected));

    await tapOn(tester, tab('nav.codes'));
    expect(location(app), '/accounts');
    expect(tester.getSemantics(tab('nav.codes')), selected);

    // There is no going back: a tab replaces the location, so Settings is chosen again.
    await tapOn(tester, tab('nav.settings'));
    expect(location(app), '/settings');
    expect(tester.getSemantics(tab('nav.settings')), selected);
    expect(tester.getSemantics(tab('nav.codes')), isNot(selected));
  });
}

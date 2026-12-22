import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/shell_page.dart';
import 'package:kemlock/app/tab_bar.dart';
import 'package:kemlock/app/two_pane.dart';
import 'package:kemlock/features/logins/login_sheet.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../fakes/fake_scanner.dart';
import '../flows/flow_kit.dart';
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';

const _github = OtpAccount(id: 'gh', issuer: 'GitHub', label: 'octocat', secret: rfcSecret, addedAt: 0);
const _gitlab = OtpAccount(id: 'gl', issuer: 'GitLab', label: 'me', secret: rfcSecret, addedAt: 0);
const _login = Login(id: 'l1', name: 'Larkspur Mail', username: 'ada@example.org', password: 'hunter2', addedAt: 0);

void main() {
  /// The app with a vault open, on a window [size] logical pixels wide and tall.
  Future<TestApp> startOn(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final app = TestApp();
    await app.pump(tester, overrides: [FakeScanner().asOverride]);
    await createVault(tester);
    return app;
  }

  const wide = Size(1200, 900);

  group('the breakpoint', () {
    test('starts at 840', () {
      expect(isWideWidth(839.9), isFalse);
      expect(isWideWidth(840), isTrue);
      expect(wideBreakpoint, 840);
    });

    test('needs a short side of 600 too: a phone held sideways is not wide', () {
      expect(isWideWidth(900, shortestSide: 400), isFalse);
      expect(isWideWidth(900, shortestSide: 600), isTrue);
      expect(isWideWidth(839, shortestSide: 839), isFalse);
    });

    test('gives the list a share of the window kept between 380 and 480', () {
      expect(listPaneWidth(840), 380);
      expect(listPaneWidth(1100), closeTo(418, 0.1));
      expect(listPaneWidth(2400), 480);
    });
  });

  testWidgets('a phone keeps the floating tab bar and no rail', (tester) async {
    await startOn(tester, const Size(393, 852));

    expect(find.byType(AppTabBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(TwoPane), findsNothing);
  });

  testWidgets('a window of 840 or more has a rail with the four tabs and the Add button, and no tab bar', (tester) async {
    // As narrow as the layout gets; the window is tall enough for the setup screen, which makes the vault first and is
    // not what this test is about
    await startOn(tester, const Size(840, 900));

    expect(find.byType(AppTabBar), findsNothing);
    expect(find.byType(NavigationRail), findsOneWidget);
    for (final tab in AppTab.values) {
      expect(
        find.descendant(of: find.byType(NavigationRail), matching: find.text(t(tab.labelId))),
        findsOneWidget,
        reason: tab.name,
      );
    }
    expect(find.byTooltip(t('nav.add')), findsOneWidget);
  });

  testWidgets('the rail changes tab, and only the Codes and Vault tabs have two panes', (tester) async {
    await startOn(tester, wide);
    expect(find.byType(TwoPane), findsOneWidget);

    for (final (tab, twoPane) in [(AppTab.settings, false), (AppTab.codes, true), (AppTab.generator, false), (AppTab.vault, true)]) {
      await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t(tab.labelId))));
      expect(find.byType(TwoPane), twoPane ? findsOneWidget : findsNothing, reason: tab.name);
    }
  });

  testWidgets('an account opens in the right pane, not a sheet, and closing it brings the placeholder back', (tester) async {
    final app = await startOn(tester, wide);
    await app.controller.addAccounts([_github, _gitlab]);
    await tester.pumpAndSettle();
    await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t('nav.codes'))));
    expect(find.text(t('app.detail.empty.title')), findsOneWidget);

    await tapOn(tester, accountRow('GitHub'));

    expect(accountSheet, findsOneWidget);
    expect(find.byType(AppBottomSheet), findsNothing);
    expect(find.text(t('app.detail.empty.title')), findsNothing);
    // Beside the list, which stays where it was
    expect(tester.getTopLeft(accountSheet).dx, greaterThan(listPaneWidth(wide.width - 89)));
    expect(accountRow('GitLab'), findsOneWidget);

    // One close button, the pane's: the account's own is left out in the pane
    final close = find.byTooltip(MaterialLocalizations.of(tester.element(find.byType(TwoPane))).closeButtonTooltip);
    expect(close, findsOneWidget);
    await tapOn(tester, close);
    expect(accountSheet, findsNothing);
    expect(find.text(t('app.detail.empty.title')), findsOneWidget);
  });

  testWidgets('choosing another account puts it in the pane in place of the first', (tester) async {
    final app = await startOn(tester, wide);
    await app.controller.addAccounts([_github, _gitlab]);
    await tester.pumpAndSettle();
    await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t('nav.codes'))));

    await tapOn(tester, accountRow('GitHub'));
    await tapOn(tester, accountRow('GitLab'));

    expect(accountSheet, findsOneWidget);
    expect(find.descendant(of: accountSheet, matching: find.textContaining('GitLab')), findsWidgets);
    expect(find.descendant(of: accountSheet, matching: find.textContaining('octocat')), findsNothing);
  });

  testWidgets('hides the placeholder from the first frame when a detail opens', (tester) async {
    final app = await startOn(tester, wide);
    await app.controller.addAccounts([_github]);
    await tester.pumpAndSettle();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    await tester.pump();
    await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t('nav.codes'))));

    await tester.tap(accountRow('GitHub'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(accountSheet, findsOneWidget);
    expect(find.text(t('app.detail.empty.title')), findsNothing);
    await tester.pumpAndSettle();
  });

  testWidgets('a login on the Vault tab opens in the pane too', (tester) async {
    final app = await startOn(tester, wide);
    await app.controller.addLogin(_login);
    await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t('nav.vault'))));

    await tapOn(tester, find.text('Larkspur Mail'));

    expect(find.byType(LoginSheet), findsOneWidget);
    expect(find.byType(AppBottomSheet), findsNothing);
    expect(tester.getTopLeft(find.byType(LoginSheet)).dx, greaterThan(listPaneWidth(wide.width - 89)));

    // Its row in the list is marked, for the eye and for a screen reader, until the pane lets the login go
    final row = find.byWidgetPredicate((widget) => widget is GroupRow && widget.primary == 'Larkspur Mail');
    final name = find.descendant(of: row, matching: find.text('Larkspur Mail'));
    expect(tester.getSemantics(name), isSemantics(isSelected: true));
    await tapOn(tester, find.byTooltip('Close'));
    expect(tester.widget<GroupRow>(row).selected, isFalse);
    expect(tester.getSemantics(name), isNot(isSemantics(isSelected: true)));
  });

  testWidgets('a login whose pane went away with another page is no longer marked', (tester) async {
    final app = await startOn(tester, wide);
    await app.controller.addLogin(_login);
    await tapOn(tester, find.descendant(of: find.byType(NavigationRail), matching: find.text(t('nav.vault'))));
    await tapOn(tester, find.text('Larkspur Mail'));
    final row = find.byWidgetPredicate((widget) => widget is GroupRow && widget.primary == 'Larkspur Mail');
    expect(tester.widget<GroupRow>(row).selected, isTrue);

    tester.view.physicalSize = const Size(393, 852);
    await tester.pumpAndSettle();
    tester.view.physicalSize = wide;
    await tester.pumpAndSettle();

    expect(find.byType(LoginSheet), findsNothing);
    expect(tester.widget<GroupRow>(row).selected, isFalse);
  });

  testWidgets('the Add button of the rail still opens its sheet over everything', (tester) async {
    await startOn(tester, wide);

    await tapOn(tester, find.byTooltip(t('nav.add')));

    expect(find.byType(AppBottomSheet), findsOneWidget);
  });

  testWidgets('the page is laid out for the width of its pane', (tester) async {
    await startOn(tester, wide);

    final list = tester.getRect(find.byType(ShellPage).first);
    expect(list.width, closeTo(listPaneWidth(wide.width - 89), 0.001));
  });

  testWidgets('a page under the wide layout leaves less room for the tab bar it does not have', (tester) async {
    late EdgeInsets inWide;
    late EdgeInsets onPhone;
    await pumpOnPage(
      tester,
      Builder(
        builder: (context) {
          onPhone = ShellPage.padding(context);
          return WideLayout(
            child: Builder(
              builder: (context) {
                inWide = ShellPage.padding(context);
                return const SizedBox();
              },
            ),
          );
        },
      ),
    );

    expect(onPhone.bottom - inWide.bottom, ShellPage.bottomClearance - 32);
  });

  group('a sheet opened from the list', () {
    Future<void> pumpList(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpScreen(
        tester,
        TwoPane(
          list: Builder(
            builder: (context) => Column(
              children: [
                TextButton(
                  onPressed: () =>
                      showAppBottomSheet<void>(context, label: 'Item', inDetailPane: true, builder: (_) => const Text('item body')),
                  child: const Text('item'),
                ),
                TextButton(
                  onPressed: () => showAppBottomSheet<void>(context, label: 'Other', builder: (_) => const Text('other body')),
                  child: const Text('other'),
                ),
                TextButton(
                  onPressed: () => showAppBottomSheet<void>(
                    context,
                    label: 'Answer',
                    inDetailPane: true,
                    isDismissible: false,
                    builder: (_) => const Text('answer body'),
                  ),
                  child: const Text('answer'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('opens in the pane only for an item', (tester) async {
      await pumpList(tester);

      await tapOn(tester, find.text('item'));
      expect(find.byType(AppBottomSheet), findsNothing);
      expect(find.text('item body'), findsOneWidget);

      await tapOn(tester, find.text('other'));
      expect(find.byType(AppBottomSheet), findsOneWidget);
    });

    testWidgets('stays modal when it cannot be dismissed', (tester) async {
      await pumpList(tester);

      await tapOn(tester, find.text('answer'));

      expect(find.byType(AppBottomSheet), findsOneWidget);
    });
  });
}

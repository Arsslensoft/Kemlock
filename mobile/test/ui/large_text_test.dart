import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/tab_bar.dart';
import 'package:kemlock/features/accounts/add_account_sheet.dart';
import 'package:kemlock/features/backup/add_backup_service_sheet.dart';
import 'package:kemlock/features/cards/card_edit_sheet.dart';
import 'package:kemlock/features/contacts/add_person_sheet.dart';
import 'package:kemlock/features/identities/identity_edit_sheet.dart';
import 'package:kemlock/features/logins/login_edit_sheet.dart';
import 'package:kemlock/features/vault/add_to_vault_sheet.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../flows/flow_kit.dart';
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';

/// A small phone at twice the usual text size: every main page and sheet is laid out with nothing run over.
void main() {
  Future<TestApp> open(WidgetTester tester) async {
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    final controller = app.container.read(vaultControllerProvider.notifier);
    await controller.addAccount(
      const OtpAccount(id: 'a', issuer: 'Larkspur Mail', label: 'ada@example.org', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0),
    );
    await controller.addLogin(const Login(id: 'l', name: 'Larkspur Mail', username: 'ada@example.org', password: 'password', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump(const Duration(milliseconds: 500));
    return app;
  }

  /// Fails on the first overflow [name] reported, and scrolls through it so that what is built late is laid out too.
  Future<void> check(WidgetTester tester, String name) async {
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull, reason: name);
    final scrolls = find.byType(Scrollable).hitTestable();
    if (scrolls.evaluate().isEmpty) return;
    for (var page = 0; page < 6; page++) {
      await tester.drag(scrolls.first, const Offset(0, -400), warnIfMissed: false);
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull, reason: '$name, scrolled');
    }
  }

  testWidgets('at 150% text the theme and the language get the whole row for their choices', (tester) async {
    await open(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    await tester.pump(const Duration(milliseconds: 500));
    await tapOn(tester, tab('nav.settings'));
    for (final (label, choice) in [('settings.theme', 'settings.theme.dark'), ('app.settings.language', null)]) {
      final row = find.widgetWithText(GroupRow, t(label));
      await tester.scrollUntilVisible(row, 300, scrollable: find.byType(Scrollable).hitTestable().first);
      await tester.pump(const Duration(seconds: 1));
      final title = tester.getRect(find.descendant(of: row, matching: find.text(t(label))));
      final control = tester.getRect(find.descendant(of: row, matching: find.byWidgetPredicate((w) => w is SegmentedControl)));
      expect(control.top, greaterThanOrEqualTo(title.bottom), reason: label);
      expect(control.width, greaterThan(210), reason: label);
      if (choice != null) expect(find.descendant(of: row, matching: find.text(t(choice))), findsOneWidget);
    }
  });

  for (final page in ['nav.vault', 'nav.codes', 'nav.generator', 'nav.settings']) {
    testWidgets('the $page page fits at 200% text', (tester) async {
      await open(tester);
      await tapOn(tester, tab(page));
      await check(tester, page);
    });
  }

  for (final (name, show) in <(String, Future<void> Function(BuildContext))>[
    ('add', showAddToVaultSheet),
    ('add code', showAddAccountSheet),
    ('add backup codes', showAddBackupServiceSheet),
    ('add person', showAddPersonSheet),
    ('new login', showLoginEditSheet),
    ('new card', showCardEditSheet),
    ('new identity', showIdentityEditSheet),
  ]) {
    testWidgets('the $name sheet fits at 200% text', (tester) async {
      await open(tester);
      unawaited(show(tester.element(find.byType(AppTabBar))));
      await check(tester, name);
    });
  }
}

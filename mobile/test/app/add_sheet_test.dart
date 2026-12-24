// The "Add" sheet the + button opens on every tab: what leads it on each, and the second sheet for keys and people.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/tab_bar.dart';
import 'package:kemlock/features/accounts/add_account_sheet.dart';
import 'package:kemlock/features/backup/add_backup_service_sheet.dart';
import 'package:kemlock/features/cards/card_edit_sheet.dart';
import 'package:kemlock/features/logins/login_edit_sheet.dart';
import 'package:kemlock/features/notes/note_page.dart';
import 'package:kemlock/features/vault/add_to_vault_sheet.dart';
import 'package:kemlock/features/vault/shown_filter.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../flows/flow_kit.dart';
import '../helpers/app_harness.dart';
import '../helpers/test_app.dart';

const _vaultRows = [
  'vault.add.login',
  'vault.add.card',
  'vault.add.identity',
  'vault.add.note',
  'files.add',
  'vault.add.passkey',
  'vault.add.keys',
];
const _codeRows = ['vault.add.otp', 'vault.add.recovery'];

/// The sheet's rows from top to bottom, by their string ids, and the ids of those in the accent colour.
(List<String>, List<String>) _rows(WidgetTester tester) {
  final rows = tester.widgetList<GroupRow>(find.descendant(of: find.byType(AddToVaultSheet), matching: find.byType(GroupRow))).toList();
  String idOf(GroupRow row) => [..._vaultRows, ..._codeRows].firstWhere((id) => t(id) == row.primary);
  return ([for (final row in rows) idOf(row)], [for (final row in rows.where((row) => row.accent)) idOf(row)]);
}

void main() {
  Future<TestApp> openVault(WidgetTester tester) async {
    final app = await startApp(tester, TestApp());
    await createVault(tester);
    return app;
  }

  Future<void> add(WidgetTester tester) =>
      tapOn(tester, find.descendant(of: find.byType(AppTabBar), matching: find.bySemanticsLabel(t('nav.add'))));

  testWidgets('leads with a login on the Vault, Generator and Settings tabs, the codes under the kinds', (tester) async {
    final app = await openVault(tester);
    for (final path in ['/vault', '/generator', '/settings']) {
      await goTo(tester, app, path);
      await add(tester);

      final (rows, accent) = _rows(tester);
      expect(rows, [..._vaultRows, ..._codeRows], reason: path);
      expect(accent, ['vault.add.login'], reason: path);
      Navigator.of(tester.element(find.byType(AddToVaultSheet))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('leads with the codes on the Codes tab, "2FA code" first', (tester) async {
    await openVault(tester);
    await tapOn(tester, tab('nav.codes'));
    await add(tester);

    final (rows, accent) = _rows(tester);
    expect(rows, [..._codeRows, ..._vaultRows]);
    expect(accent, ['vault.add.otp']);
  });

  testWidgets('leads with the kind the Vault filter shows', (tester) async {
    await openVault(tester);
    await tester.pump(const Duration(seconds: 10));
    for (final (filter, id) in [
      (VaultFilter.cards, 'vault.add.card'),
      (VaultFilter.files, 'files.add'),
      (VaultFilter.keys, 'vault.add.keys'),
      (VaultFilter.all, 'vault.add.login'),
    ]) {
      unawaited(showAddToVaultSheet(tester.element(find.byType(AppTabBar)), lead: filter));
      await tester.pumpAndSettle();

      final (rows, accent) = _rows(tester);
      expect(rows, [id, ..._vaultRows.where((row) => row != id), ..._codeRows], reason: filter.name);
      expect(accent, [id], reason: filter.name);
      Navigator.of(tester.element(find.byType(AddToVaultSheet))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('takes the filter from the Vault tab when + is pressed there', (tester) async {
    final app = await openVault(tester);
    await app.controller.addCard(const PaymentCard(id: 'c1', name: 'Visa', number: '4111111111111111', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, find.byKey(const ValueKey(VaultFilter.cards)));

    await add(tester);

    expect(_rows(tester).$2, ['vault.add.card']);
  });

  testWidgets('opens what a row adds, over whichever tab it was opened on', (tester) async {
    final app = await openVault(tester);
    await goTo(tester, app, '/settings');

    for (final (row, sheet) in [
      ('vault.add.login', LoginEditSheet),
      ('vault.add.otp', AddAccountSheet),
      ('vault.add.recovery', AddBackupServiceSheet),
    ]) {
      await add(tester);
      await tapOn(tester, find.text(t(row)));

      expect(find.byType(AddToVaultSheet), findsNothing, reason: row);
      expect(find.byType(sheet), findsOneWidget, reason: row);
      expect(location(app), '/settings', reason: row);
      Navigator.of(tester.element(find.byType(sheet))).pop();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('a new note from another tab goes over it, and Back returns there', (tester) async {
    final app = await openVault(tester);
    await goTo(tester, app, '/settings');

    await add(tester);
    await tapOn(tester, find.text(t('vault.add.note')));
    expect(find.byType(NotePage), findsOneWidget);
    await tapOn(tester, find.bySemanticsLabel(t('nav.back')));

    expect(find.byType(NotePage), findsNothing);
    expect(location(app), '/settings');
  });

  testWidgets('shows the kind of what was just added, and leaves the filter alone when nothing was', (tester) async {
    final app = await openVault(tester);
    VaultFilter shown() => app.container.read(shownVaultFilterProvider);

    await add(tester);
    await tapOn(tester, find.text(t('vault.add.card')));
    Navigator.of(tester.element(find.byType(CardEditSheet))).pop();
    await tester.pumpAndSettle();
    expect(shown(), VaultFilter.logins);

    await add(tester);
    await tapOn(tester, find.text(t('vault.add.card')));
    await tester.enterText(field(t('cards.field.name')), 'Everyday');
    await tester.enterText(field(t('cards.field.number')), '4111111111111111');
    await tester.pump();
    await tapOn(tester, find.descendant(of: find.byType(CardEditSheet), matching: find.text(t('cards.save'))));
    await tester.pumpAndSettle();
    expect(app.state.cards, hasLength(1));
    expect(shown(), VaultFilter.cards);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('keeps keys and people behind one row, on a second sheet', (tester) async {
    await openVault(tester);
    await add(tester);
    expect(find.text(t('vault.add.generateKey')), findsNothing);

    await tapOn(tester, find.text(t('vault.add.keys')));

    expect(find.byType(AddToVaultSheet), findsNothing);
    final sheet = find.byType(AddKeysAndPeopleSheet);
    for (final id in ['vault.add.generateKey', 'vault.add.importKey', 'vault.add.contact', 'contacts.person.add']) {
      expect(
        find.descendant(of: sheet, matching: find.text(t(id))),
        findsOneWidget,
        reason: id,
      );
    }
  });

  testWidgets('scrolls on a small phone with large text', (tester) async {
    await openVault(tester);
    await tester.pump(const Duration(seconds: 10));
    tester.view.physicalSize = const Size(320, 568) * 3;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();

    unawaited(showAddToVaultSheet(tester.element(find.byType(AppTabBar))));
    await tester.pumpAndSettle();
    final last = find.descendant(of: find.byType(AddToVaultSheet), matching: find.text(t('vault.add.recovery')));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();

    expect(tester.getRect(last).bottom, lessThanOrEqualTo(568));
  });
}

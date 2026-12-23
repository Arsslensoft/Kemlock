import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/accounts/add_account_sheet.dart';
import 'package:kemlock/features/backup/add_backup_service_sheet.dart';
import 'package:kemlock/features/contacts/add_contact_sheet.dart';
import 'package:kemlock/features/contacts/add_person_sheet.dart';
import 'package:kemlock/features/keys/generate_key_sheet.dart';
import 'package:kemlock/features/sends/new_send_sheet.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart';
import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';

void main() {
  /// The app with [show]'s sheet open.
  Future<void> open(WidgetTester tester, Future<void> Function(BuildContext context) show) async {
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    await tester.pump(const Duration(seconds: 10));
    unawaited(show(tester.element(find.byType(Scaffold).first)));
    await tester.pumpAndSettle();
  }

  /// Back, as a tap outside the sheet does.
  Future<void> back(WidgetTester tester, Type sheet) async {
    unawaited(Navigator.of(tester.element(find.byType(sheet))).maybePop());
    await tester.pump(const Duration(seconds: 1));
  }

  for (final (sheet, show) in <(Type, Future<void> Function(BuildContext))>[
    (AddBackupServiceSheet, showAddBackupServiceSheet),
    (AddPersonSheet, showAddPersonSheet),
    (GenerateKeySheet, showGenerateKeySheet),
    (NewSendSheet, showNewSendSheet),
  ]) {
    testWidgets('$sheet asks before it drops what was typed, and not when nothing was', (tester) async {
      await open(tester, show);
      await back(tester, sheet);
      await tester.pumpAndSettle();
      expect(find.byType(sheet), findsNothing);

      unawaited(show(tester.element(find.byType(Scaffold).first)));
      await tester.pumpAndSettle();
      await tester.enterText(find.descendant(of: find.byType(sheet), matching: find.byType(TextField)).first, 'Larkspur');
      await tester.pump();
      await back(tester, sheet);
      expect(find.text(t('app.unsaved.title')), findsOneWidget);
      await tapOn(tester, find.text(t('app.unsaved.discard')));
      expect(find.byType(sheet), findsNothing);
    });
  }

  testWidgets('a pasted key asks before it is dropped', (tester) async {
    await open(tester, showAddContactSheet);
    await tapOn(tester, find.text(t('contacts.add.paste')));
    await tester.enterText(find.descendant(of: find.byType(AddContactSheet), matching: find.byType(TextField)), 'Larkspur');
    await tester.pump();

    await back(tester, AddContactSheet);

    expect(find.text(t('app.unsaved.title')), findsOneWidget);
  });

  testWidgets('adding a code by hand asks before it drops what was typed', (tester) async {
    await open(tester, showAddAccountSheet);
    await tapOn(tester, find.text(t('addAccount.tab.manual')));
    await tester.enterText(find.descendant(of: find.byType(AddAccountSheet), matching: find.byType(TextField)).first, 'Larkspur');
    await tester.pump();

    await back(tester, AddAccountSheet);

    expect(find.text(t('app.unsaved.title')), findsOneWidget);
    await tapOn(tester, find.text(t('app.unsaved.keep')));
    expect(find.byType(AddAccountSheet), findsOneWidget);
  });
}

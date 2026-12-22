// The recovery codes under the codes on the Codes tab (routes/backup.tsx was a tab of their own), in the whole app on a vault
// in memory.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/backup/add_backup_service_sheet.dart';
import 'package:kemlock/features/backup/recovery_codes.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../flows/flow_kit.dart' show goTo;
import '../../helpers/test_app.dart';
import 'backup_test_kit.dart';

final github = service('gh', 'GitHub', ['aaaaa-11111', 'bbbbb-22222', 'ccccc-33333', 'ddddd-44444'], used: 1);
final google = service('go', 'Google', ['1234 5678', '2345 6789', '3456 7890'], used: 1);

Future<void> _open(WidgetTester tester, String name) async {
  await tester.tap(find.text(name));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a vault with nothing shows the codes’ empty state, and no recovery codes', (tester) async {
    await openRecoveryCodes(tester);

    expect(find.text(t('app.empty.otp.title')), findsOneWidget);
    expect(find.text(t('app.empty.otp.body')), findsOneWidget);
    expect(find.byType(RecoveryCodes), findsNothing);
  });

  testWidgets('accounts without recovery codes get a row that adds them, over which accounts have none', (tester) async {
    await openRecoveryCodes(tester, accounts: [account('1', 'Steam')]);

    expect(find.text(t('app.tab.backupCodes').toUpperCase()), findsOneWidget);
    expect(find.text(t('coverage.summary', {'covered': 0, 'total': 1})), findsOneWidget);
    expect(tester.getTopLeft(find.text(t('coverage.title'))).dy, greaterThan(tester.getTopLeft(find.text(t('backup.addRow'))).dy));
    await tester.tap(find.text(t('backup.addRow')));
    await tester.pumpAndSettle();

    expect(find.byType(AddBackupServiceSheet), findsOneWidget);
  });

  testWidgets('recovery codes without accounts show under a short empty state', (tester) async {
    await openRecoveryCodes(tester, services: [github]);

    expect(find.text(t('app.empty.otp.title')), findsOneWidget);
    expect(find.text(t('app.empty.otp.body')), findsNothing);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text(t('backupCard.left', {'unused': 3, 'total': 4})), findsOneWidget);
  });

  testWidgets('no card starts open, and one opens at a time', (tester) async {
    await openRecoveryCodes(tester, services: [github, google]);
    expect(find.text('bbbbb-22222'), findsNothing);
    expect(find.text('2345 6789'), findsNothing);

    await _open(tester, 'GitHub');
    expect(find.text('bbbbb-22222'), findsOneWidget);

    await _open(tester, 'Google');
    expect(find.text('bbbbb-22222'), findsNothing);
    expect(find.text('2345 6789'), findsOneWidget);

    await _open(tester, 'Google');
    expect(find.text('2345 6789'), findsNothing);
  });

  testWidgets('a link to a card opens it each time, even when the location is the same', (tester) async {
    final app = await openRecoveryCodes(tester, services: [github, google]);

    await goTo(tester, app, '/backup?open=go&at=1');
    expect(find.text('2345 6789'), findsOneWidget);

    // The person closes it, and the next link to it, at the same address but for the request number, opens it again
    await _open(tester, 'Google');
    expect(find.text('2345 6789'), findsNothing);
    await goTo(tester, app, '/backup?open=go&at=2');
    expect(find.text('2345 6789'), findsOneWidget);
  });

  testWidgets('a link to a service that is gone opens nothing', (tester) async {
    final app = await openRecoveryCodes(tester, services: [github]);

    await goTo(tester, app, '/backup?open=gone&at=1');

    expect(find.text('bbbbb-22222'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('copies the next code and crosses it off, with Undo', (tester) async {
    final clipboard = watchClipboard();
    final app = await openRecoveryCodes(tester, services: [github]);
    await _open(tester, 'GitHub');

    await tester.tap(find.text(t('backupCard.useNext')));
    await tester.pumpAndSettle();

    expect(clipboard, ['bbbbb-22222']);
    expect(app.state.backupServices.single.codes[1].used, isTrue);
    expect(app.state.backupServices.single.codes[1].usedAt, testNow.millisecondsSinceEpoch);
    expect(find.text(t('backup.usedToast')), findsOneWidget);

    await tester.tap(find.text(t('backup.undo')));
    await tester.pumpAndSettle();
    expect(app.state.backupServices.single.codes[1].used, isFalse);

    // The code doesn't stay on the clipboard, as Settings has it by default.
    await tester.pump(const Duration(seconds: 30));
    expect(clipboard, ['bbbbb-22222', '']);
  });

  testWidgets('the toast of a used code leaves the code out, and goes when the vault locks', (tester) async {
    watchClipboard();
    final app = await openRecoveryCodes(tester, services: [github]);
    await _open(tester, 'GitHub');
    await tester.tap(find.text(t('backupCard.useNext')));
    await tester.pumpAndSettle();
    expect(find.text(t('backup.usedToast')), findsOneWidget);
    expect(t('backup.usedToast'), isNot(contains('bbbbb-22222')));

    app.container.read(vaultControllerProvider.notifier).lock();
    await tester.pumpAndSettle();

    expect(find.text(t('backup.usedToast')), findsNothing);
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('crosses a code off and keeps it', (tester) async {
    final app = await openRecoveryCodes(tester, services: [github]);
    await _open(tester, 'GitHub');

    await tester.tap(find.text('ccccc-33333'));
    await tester.pumpAndSettle();

    expect(app.state.backupServices.single.codes[2].used, isTrue);
    expect(find.text(t('backupCard.left', {'unused': 2, 'total': 4})), findsOneWidget);
    expect(find.text(t('backupCard.low')), findsOneWidget);
  });

  testWidgets('deletes a service once asked, and says so', (tester) async {
    final app = await openRecoveryCodes(tester, services: [github]);
    await _open(tester, 'GitHub');

    await tester.tap(find.bySemanticsLabel(t('backupCard.tooltip.delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('backupCard.delete.confirm')));
    await tester.pumpAndSettle();

    expect(app.state.backupServices, isEmpty);
    expect(find.text(t('app.snack.backupDeleted')), findsOneWidget);
    expect(find.byType(RecoveryCodes), findsNothing);
    expect(find.text(t('app.empty.otp.body')), findsOneWidget);
  });

  group('coverage', () {
    testWidgets('asks for the codes of a service the check found without', (tester) async {
      await openRecoveryCodes(tester, services: [github], accounts: [account('1', 'GitHub'), account('2', 'Steam')]);

      expect(find.text(t('coverage.summary', {'covered': 1, 'total': 2})), findsOneWidget);
      await tester.tap(find.text(t('coverage.add')));
      await tester.pumpAndSettle();

      expect(find.byType(AddBackupServiceSheet), findsOneWidget);
      expect(tester.widget<TextField>(find.widgetWithText(TextField, t('addBackup.field.serviceName'))).controller!.text, 'Steam');
    });

    testWidgets('remembers a service that gives no codes', (tester) async {
      final app = await openRecoveryCodes(tester, services: [github], accounts: [account('1', 'GitHub'), account('2', 'Steam')]);

      await tester.tap(find.bySemanticsLabel(t('coverage.none.label', {'name': 'Steam'})));
      await tester.pumpAndSettle();

      expect(app.state.accounts.firstWhere((a) => a.id == '2').noBackupCodes, isTrue);
      expect(find.text(t('coverage.summary', {'covered': 1, 'total': 1})), findsOneWidget);
    });
  });
}

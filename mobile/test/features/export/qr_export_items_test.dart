import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/qr_export_sheet.dart';
import 'package:kemlock/models/contact.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/ui/ui.dart';

import '../../helpers/test_app.dart';
import 'transfer_harness.dart';

const _account = OtpAccount(id: 'acc', issuer: 'GitHub', label: 'octocat', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);
const _note = SecureNote(id: 'n1', title: 'Passport', addedAt: 0);
const _login = Login(id: 'l1', name: 'Larkspur Mail', password: 'hunter2', addedAt: 0);
const _key = VaultKey(
  id: 'k1',
  name: 'laptop',
  kind: KeyKind.ssh,
  algorithm: 'ed25519',
  privateKey: 'AAAA',
  origin: KeyOrigin.generated,
  addedAt: 0,
);
const _contact = Contact(id: 'c1', name: 'Grace Hopper', publicKey: 'AAAA', source: ContactSource.qr, addedAt: 0);
const _passkey = Passkey(
  id: 'p1',
  credentialId: 'AA',
  rpId: 'github.com',
  userHandle: 'AA',
  userName: 'me',
  privateKey: 'AA==',
  addedAt: 0,
);

/// The switch in the row that says [label].
Finder _switchOf(String label) => find.descendant(
  of: find.ancestor(of: find.text(label), matching: find.byType(GroupRow)),
  matching: find.byType(AppSwitch),
);

bool _on(WidgetTester tester, String label) => tester.widget<AppSwitch>(_switchOf(label)).value;

void main() {
  testWidgets('offers a switch for each kind the vault holds, all on, with how many', (tester) async {
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], notes: const [_note, _note], logins: const [_login], contacts: const [_contact]),
    );

    expect(find.text(t('qrExport.items').toUpperCase()), findsOneWidget);
    for (final label in [
      t('export.chip.notes', {'count': 2}),
      t('export.chip.logins', {'count': 1}),
      t('export.chip.contacts', {'count': 1}),
    ]) {
      expect(_switchOf(label), findsOneWidget, reason: label);
      expect(_on(tester, label), isTrue, reason: label);
    }
    // Four items would travel with the one account
    expect(find.text(t('qrExport.chip.items', {'count': 4})), findsOneWidget);
    expect(find.text(t('export.chip.cards', {'count': 0})), findsNothing);
  });

  testWidgets('a switch that is turned off takes its kind out of the count', (tester) async {
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], notes: const [_note, _note], logins: const [_login]),
    );

    await tapOn(tester, _switchOf(t('export.chip.notes', {'count': 2})));

    expect(_on(tester, t('export.chip.notes', {'count': 2})), isFalse);
    expect(find.text(t('qrExport.chip.items', {'count': 1})), findsOneWidget);

    await tapOn(tester, _switchOf(t('export.chip.logins', {'count': 1})));
    expect(find.textContaining(t('qrExport.chip.items', {'count': 0})), findsNothing);
  });

  testWidgets('warns that private keys and passkeys travel, and that the password and the codes are kept apart', (tester) async {
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], keys: const [_key], passkeys: const [_passkey]),
    );

    expect(find.text(t('qrExport.privateKeys.encrypted')), findsOneWidget);
    expect(_switchOf(t('export.chip.passkeys', {'count': 1})), findsOneWidget);
  });

  testWidgets('a plain transfer warns keys are in the clear and keeps passkeys out, saying so', (tester) async {
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], keys: const [_key], passkeys: const [_passkey]),
    );

    await tapOn(tester, find.text(t('export.mode.plaintext')));

    expect(find.text(t('qrExport.privateKeys.plain')), findsOneWidget);
    expect(find.text(t('qrExport.privateKeys.encrypted')), findsNothing);
    expect(_switchOf(t('export.chip.passkeys', {'count': 1})), findsNothing);
    expect(find.text(t('qrExport.passkeysPlain', {'count': 1})), findsOneWidget);
    // The key travels, the passkey does not
    expect(find.text(t('qrExport.chip.items', {'count': 1})), findsOneWidget);
  });

  testWidgets('no warning when only logins, cards or notes travel', (tester) async {
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], logins: const [_login]),
    );

    expect(find.text(t('qrExport.privateKeys.encrypted')), findsNothing);
    expect(find.text(t('qrExport.privateKeys.plain')), findsNothing);
  });

  testWidgets('says attached files never travel, and where they go instead', (tester) async {
    final note = SecureNote(
      id: 'n2',
      title: 'Scan',
      addedAt: 0,
      attachments: const [NoteAttachment(id: 'f', name: 'a.png', size: 1, key: 'k', addedAt: 0)],
    );
    await openSheet(
      tester,
      showQrExportSheet,
      vault: RecordingVault(accounts: const [_account], notes: [note]),
    );

    expect(find.text(t('qrExport.leftOut')), findsOneWidget);
    expect(t('qrExport.leftOut'), contains(t('app.menu.export')));
  });

  testWidgets('says nothing of the kind for a vault of codes alone', (tester) async {
    await openSheet(tester, showQrExportSheet, vault: RecordingVault(accounts: const [_account]));

    expect(find.text(t('qrExport.items').toUpperCase()), findsNothing);
    expect(find.text(t('qrExport.leftOut')), findsNothing);
  });
}

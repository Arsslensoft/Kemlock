import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/import_sheet.dart';
import 'package:kemlock/features/import/keepass_import_sheet.dart';
import 'package:kemlock/platform/files.dart';
import 'package:kemlock_core/models/custom_field.dart';
import 'package:material_ui/material_ui.dart' show TextField;

import '../../fakes/fake_files.dart';
import '../../helpers/test_app.dart';
import '../export/transfer_harness.dart';

// Written by Klavidor-core's tool/fixtures/keepass_fixtures.py; the database password is "fixture password".
PickedFile _fixture(String name) => PickedFile(name: name, bytes: File('test/fixtures/import/keepass/$name').readAsBytesSync());

const _xml =
    '<?xml version="1.0" encoding="utf-8"?><KeePassFile><Meta><RecycleBinEnabled>False</RecycleBinEnabled></Meta><Root><Group>'
    '<UUID>AgICAgICAgICAgICAgICAg==</UUID><Name>Root</Name>'
    '<Entry><UUID>AAAAAAAAAAAAAAAAAAAAAQ==</UUID><String><Key>Title</Key><Value>Plain</Value></String>'
    '<String><Key>UserName</Key><Value>me</Value></String><String><Key>Password</Key><Value ProtectInMemory="True">pw</Value></String>'
    '<String><Key>Pin</Key><Value ProtectInMemory="True">1234</Value></String></Entry>'
    '</Group></Root></KeePassFile>';

Future<void> _openDatabase(WidgetTester tester, RecordingVault vault, FakeFiles files, PickedFile file) async {
  await openSheet(tester, showImportSheet, vault: vault, files: files);
  files.nextPick = file;
  // The file is a KeePass database, so the import sheet hands it to the KeePass one
  await tapOn(tester, find.text(t('import.browse')));
  expect(find.text(t('import.keepass.title')), findsWidgets);
}

Future<void> _unlock(WidgetTester tester, String password) async {
  await tester.enterText(fieldLabelled('import.keepass.field.password'), password);
  await tester.pump();
  await tapOn(tester, find.text(t('import.keepass.open')));
}

void main() {
  testWidgets('opens a database chosen in the import sheet, and imports its logins and codes', (tester) async {
    final vault = RecordingVault();
    final files = FakeFiles();
    await _openDatabase(tester, vault, files, _fixture('kdbx4-aeskdf-aes-chacha20.kdbx'));
    expect(find.text('kdbx4-aeskdf-aes-chacha20.kdbx'), findsOneWidget);

    await tester.enterText(fieldLabelled('import.keepass.field.password'), 'fixture password');
    await tester.pump();
    await tester.ensureVisible(find.text(t('import.keepass.open')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('import.keepass.open')));
    await pumpUntilFound(tester, find.text(t('export.chip.logins', {'count': 2})));

    expect(find.text(t('export.chip.accounts', {'count': 1})), findsOneWidget);
    expect(find.text(t('import.keepass.recycled', {'count': 1})), findsOneWidget);
    // Once the database is open the password is not left in its field
    expect(tester.widget<TextField>(fieldLabelled('import.keepass.field.password')).controller!.text, isEmpty);
    await tapOn(tester, find.text(t('import.button.items')));

    final logins = vault.loginImports.single;
    expect(logins.first.websites, ['fixture.example']);
    expect(logins.map((login) => login.name), ['Fixture login', 'In folder']);
    expect(logins.first.password, 'fixture-pass-1');
    expect([for (final field in logins.first.fields) (field.name, field.kind)], [('Token', CustomFieldKind.hidden)]);
    final accounts = vault.imports.single.accounts;
    expect(accounts.single.secret, 'JBSWY3DPEHPK3PXP');
    expect(accounts.single.id, logins.first.accountId);
    expect(find.text(t('import.keepass.title')), findsNothing);
  });

  testWidgets('says a wrong password is wrong, and imports nothing', (tester) async {
    final vault = RecordingVault();
    final files = FakeFiles();
    await _openDatabase(tester, vault, files, _fixture('kdbx4-aeskdf-aes-chacha20.kdbx'));

    await _unlock(tester, 'not the password');
    await pumpUntilFound(tester, find.text(t('import.keepass.error.wrongCredentials')));
    expect(vault.loginImports, isEmpty);
  });

  testWidgets('opens a database that needs a password and a key file', (tester) async {
    final vault = RecordingVault();
    final files = FakeFiles();
    await _openDatabase(tester, vault, files, _fixture('kdbx4-argon2id-chacha20-keyfile.kdbx'));

    files.nextPick = _fixture('fixture.keyx');
    await tapOn(tester, find.text(t('import.keepass.keyFile.choose')));
    expect(find.text('fixture.keyx'), findsOneWidget);
    await tester.enterText(fieldLabelled('import.keepass.field.password'), 'fixture password');
    await tester.pump();
    await tester.ensureVisible(find.text(t('import.keepass.open')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('import.keepass.open')));
    await pumpUntilFound(tester, find.text(t('export.chip.logins', {'count': 2})));
  });

  testWidgets('says a file that is not KeePass cannot be opened', (tester) async {
    final vault = RecordingVault();
    final files = FakeFiles();
    await openSheet(tester, (context) => showKeePassImportSheet(context), vault: vault, files: files);

    files.nextPick = FakeFiles.text('notes.txt', 'just some text');
    await tapOn(tester, find.text(t('import.browse')));
    expect(find.text(t('import.keepass.error.unsupported')), findsOneWidget);
  });

  testWidgets('reads KeePass\'s unencrypted XML export without a password, protected values as hidden fields', (tester) async {
    final vault = RecordingVault();
    final files = FakeFiles();
    await openSheet(tester, (context) => showKeePassImportSheet(context), vault: vault, files: files);

    files.nextPick = PickedFile(name: 'export.xml', bytes: Uint8List.fromList(utf8.encode(_xml)));
    await tapOn(tester, find.text(t('import.browse')));
    expect(find.text(t('import.plaintext.detected')), findsOneWidget);
    await tapOn(tester, find.text(t('import.keepass.open')));
    await pumpUntilFound(tester, find.text(t('export.chip.logins', {'count': 1})));
    await tapOn(tester, find.text(t('import.button.items')));

    final login = vault.loginImports.single.single;
    expect((login.name, login.password), ('Plain', 'pw'));
    expect([for (final field in login.fields) (field.name, field.value, field.kind)], [('Pin', '1234', CustomFieldKind.hidden)]);
  });

  testWidgets('offers KeePass among the sources of the import sheet', (tester) async {
    await openSheet(tester, showImportSheet, vault: RecordingVault(), files: FakeFiles());

    await tapOn(tester, find.text(t('import.keepass.source')));
    expect(find.text(t('import.keepass.title')), findsWidgets);
    expect(find.text(t('import.title')), findsNothing);
  });
}

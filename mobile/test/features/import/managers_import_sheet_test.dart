import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/import_sheet.dart';
import 'package:kemlock/platform/files.dart' show PickedFile;
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_files.dart';
import '../../helpers/test_app.dart';
import '../export/transfer_harness.dart';

String _fixture(String name) => File('test/fixtures/import/managers/$name').readAsStringSync();

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    final bytes = utf8.encode(value);
    archive.addFile(ArchiveFile(key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

/// The import sheet over an empty vault, and a way to choose a file in it.
class _Sheet {
  _Sheet(this.tester);

  final WidgetTester tester;
  final files = FakeFiles();
  final vault = RecordingVault();

  Future<void> open() => openSheet(tester, showImportSheet, vault: vault, files: files);

  Future<void> choose(String content, String name) async {
    files.nextPick = FakeFiles.text(name, content);
    await tapOn(tester, find.text(t('import.browse')));
  }

  Future<void> chooseBytes(Uint8List bytes, String name) async {
    files.nextPick = PickedFile(name: name, bytes: bytes, path: '/picked/$name');
    await tapOn(tester, find.text(t('import.browse')));
  }

  Future<void> read() => tapOn(tester, find.text(t('import.read')));

  /// The button that adds what the file holds: its label says "Import" for items alone, or counts the codes.
  Future<void> importNow() async {
    final items = find.text(t('import.button.items'));
    await tapOn(tester, items.evaluate().isNotEmpty ? items : find.text(t('import.button.merge', {'count': 1})));
  }

  Future<void> type(String fieldId, String text, [Map<String, Object?> args = const {}]) async {
    await tester.enterText(fieldLabelled(fieldId, args), text);
    await tester.pump();
  }
}

Future<_Sheet> _open(WidgetTester tester) async {
  final sheet = _Sheet(tester);
  await sheet.open();
  return sheet;
}

Finder _chip(String id, int count) => find.text(t(id, {'count': count}));

/// Whether the button labelled [label] is switched off.
bool _disabled(WidgetTester tester, String label) {
  final button = find.ancestor(of: find.text(label), matching: find.bySubtype<FilledButton>());
  return tester.widget<FilledButton>(button).onPressed == null;
}

void main() {
  group('password managers', () {
    testWidgets('reads a Bitwarden export of every kind of item, and adds them all', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(_fixture('bitwarden.json'), 'bitwarden_export.json');
      expect(find.text(t('import.detected', {'app': 'Bitwarden'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.logins', 2), findsOneWidget);
      expect(_chip('export.chip.cards', 1), findsOneWidget);
      expect(_chip('export.chip.identities', 1), findsOneWidget);
      // Another app's entries are only ever added: no merge or replace to choose
      expect(find.text(t('import.mode.replace')), findsNothing);
      await sheet.importNow();

      final state = sheet.vault.state;
      expect((state.logins.length, state.cards.length, state.identities.length, state.notes.length), (2, 1, 1, 1));
      expect(state.logins.first.accountId, isNotNull);
      expect(sheet.vault.imports.single.accounts, hasLength(1));
    });

    testWidgets('asks for the password of a password-protected Bitwarden export, and opens it with the right one', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(_fixture('bitwarden-encrypted.json'), 'bitwarden_encrypted_export.json');
      expect(find.text(t('import.detected.encrypted', {'app': 'Bitwarden'})), findsOneWidget);
      expect(find.text(t('import.read')), findsNothing);

      await sheet.type('import.field.appPassword', 'not it', {'app': 'Bitwarden'});
      await tapOn(tester, find.text(t('import.decrypt')));
      await pumpUntilFound(tester, find.text(t('import.error.badPassword')));
      expect(sheet.vault.imports, isEmpty);

      await sheet.type('import.field.appPassword', 'correct horse battery staple', {'app': 'Bitwarden'});
      await tapOn(tester, find.text(t('import.decrypt')));
      await pumpUntilFound(tester, _chip('export.chip.logins', 1));
      await sheet.importNow();

      expect(sheet.vault.state.logins.single.password, 'anchor-chain-42');
      expect(sheet.vault.state.notes.single.title, 'Harbour master');
    });

    testWidgets('reads a LastPass CSV, its secure notes as cards and identities', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(_fixture('lastpass.csv'), 'lastpass_export.csv');
      expect(find.text(t('import.detected', {'app': 'LastPass'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.logins', 2), findsOneWidget);
      expect(_chip('export.chip.cards', 1), findsOneWidget);
      expect(_chip('export.chip.identities', 2), findsOneWidget);
      await sheet.importNow();

      expect(sheet.vault.state.cards.single.number, '4111111111111111');
    });

    testWidgets('reads a 1PUX zip, and says the trashed item was left out', (tester) async {
      final sheet = await _open(tester);

      await sheet.chooseBytes(
        _zip({'export.attributes': '{"version":3}', 'export.data': _fixture('onepassword-export.data.json')}),
        'export.1pux',
      );
      expect(find.text(t('import.detected', {'app': '1Password'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.logins', 1), findsOneWidget);
      expect(_chip('export.chip.cards', 1), findsOneWidget);
      expect(_chip('export.chip.identities', 2), findsOneWidget);
      expect(find.textContaining(t('import.cxf.skip.trashed')), findsOneWidget);
    });

    testWidgets('reads Dashlane’s zip of CSV files', (tester) async {
      final sheet = await _open(tester);

      await sheet.chooseBytes(
        _zip({'credentials.csv': _fixture('dashlane/credentials.csv'), 'securenotes.csv': _fixture('dashlane/securenotes.csv')}),
        'Dashlane.zip',
      );
      expect(find.text(t('import.detected', {'app': 'Dashlane'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.logins', 2), findsOneWidget);
    });

    testWidgets('reads Proton Pass’s unencrypted export', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(_fixture('proton-pass.json'), 'Proton Pass export.json');
      expect(find.text(t('import.detected', {'app': 'Proton Pass'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.cards', 1), findsOneWidget);
      expect(_chip('export.chip.identities', 1), findsOneWidget);
    });

    testWidgets('reads Enpass’s JSON', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(_fixture('enpass.json'), 'enpass.json');
      expect(find.text(t('import.detected', {'app': 'Enpass'})), findsOneWidget);
      await sheet.read();

      expect(_chip('export.chip.cards', 1), findsOneWidget);
      expect(_chip('export.chip.identities', 1), findsOneWidget);
    });

    testWidgets('explains that an encrypted Proton Pass export has to be exported again', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose(
        jsonEncode({'encrypted': true, 'version': '1.0.0', 'salt': 'c2FsdA==', 'data': '-----BEGIN PGP MESSAGE-----\nx'}),
        'proton.json',
      );
      await sheet.read();

      expect(find.text(t('import.error.protonEncrypted')), findsOneWidget);
    });

    testWidgets('reads a browser’s CSV of logins', (tester) async {
      final sheet = await _open(tester);

      const csv = 'name,url,username,password\nGitHub,https://github.com,me,pw\nMail,https://mail.example.com,me,pw2\n';
      await sheet.choose(csv, 'Chrome Passwords.csv');
      expect(find.text(t('import.detected', {'app': t('import.source.csv')})), findsOneWidget);
      // Its columns have the usual names, so nothing is asked about them
      expect(find.text(t('import.columns.title').toUpperCase()), findsNothing);
      await sheet.read();
      await sheet.importNow();

      expect(sheet.vault.state.logins.map((login) => login.name), ['GitHub', 'Mail']);
    });
  });

  group('a CSV nobody knows', () {
    testWidgets('asks which column is which, and reads the file by the choice', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose('Site,Who,Secret\nGitHub,me,hunter2\nMail,me,pw\n', 'mine.csv');
      expect(find.text(t('import.columns.title').toUpperCase()), findsOneWidget);
      expect(_disabled(tester, t('import.read')), isFalse);

      // The guess has no username: say the Who column is
      await tapOn(tester, find.byKey(const ValueKey('import-column-username')));
      await tapOn(tester, find.text('Who').last);
      await sheet.read();

      expect(_chip('export.chip.logins', 2), findsOneWidget);
      await sheet.importNow();

      expect(sheet.vault.state.logins.map((login) => login.username), ['me', 'me']);
      expect(sheet.vault.state.logins.map((login) => login.password), ['hunter2', 'pw']);
    });

    testWidgets('does not read it until a password, username or address column is chosen', (tester) async {
      final sheet = await _open(tester);

      await sheet.choose('Site,Who\nGitHub,me\n', 'mine.csv');

      expect(find.text(t('import.columns.needed')), findsOneWidget);
      expect(_disabled(tester, t('import.read')), isTrue);
    });
  });
}

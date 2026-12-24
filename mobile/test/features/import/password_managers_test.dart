import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/formats/import_extras.dart';
import 'package:kemlock/features/import/import_merge.dart';
import 'package:kemlock/features/import/importers.dart' show ImportError, ImportErrorCode;
import 'package:kemlock/features/import/password_managers.dart';

String _fixture(String name) => File('test/fixtures/import/managers/$name').readAsStringSync();

Uint8List _zip(Map<String, String> files) {
  final archive = Archive();
  for (final MapEntry(:key, :value) in files.entries) {
    final bytes = utf8.encode(value);
    archive.addFile(ArchiveFile(key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encodeBytes(archive));
}

Future<ImportPreview> _read(ManagerSource source, String text, {String? password, Map<String, int>? mapping}) {
  var next = 0;
  return readManager(source, text, password: password, mapping: mapping, newId: () => 'id-${next++}', now: 1700000000000);
}

Matcher _throwsCode(ImportErrorCode code) => throwsA(isA<ImportError>().having((e) => e.code, 'code', code));

void main() {
  group('detectManager', () {
    test('tells each manager’s export from its text', () {
      expect(detectManager(_fixture('bitwarden.json')), (source: ManagerSource.bitwarden, encrypted: false));
      expect(detectManager(_fixture('bitwarden-encrypted.json')), (source: ManagerSource.bitwarden, encrypted: true));
      expect(detectManager(_fixture('lastpass.csv')), (source: ManagerSource.lastPass, encrypted: false));
      expect(detectManager(_fixture('onepassword.csv')), (source: ManagerSource.onePassword, encrypted: false));
      expect(detectManager(_fixture('onepassword-export.data.json')), (source: ManagerSource.onePassword, encrypted: false));
      expect(detectManager(_fixture('proton-pass.json')), (source: ManagerSource.protonPass, encrypted: false));
      expect(detectManager(_fixture('enpass.json')), (source: ManagerSource.enpass, encrypted: false));
      expect(detectManager('name,url,username,password\nGitHub,https://github.com,me,pw\n'), (source: ManagerSource.csv, encrypted: false));
      expect(detectManager('Site,Who,Secret\nGitHub,me,pw\n'), (source: ManagerSource.genericCsv, encrypted: false));
    });

    test('leaves the authenticators, Credential Exchange files, links and Klavidor’s own exports to the older detection', () {
      expect(detectManager('otpauth://totp/Dropbox:me?secret=JBSWY3DPEHPK3PXP&issuer=Dropbox\n'), isNull);
      expect(
        detectManager(
          jsonEncode({
            'header': {'slots': null},
            'db': {'version': 2, 'entries': []},
          }),
        ),
        isNull,
      );
      expect(detectManager('{"hello": "world"}'), isNull);
      expect(detectManager('no export here'), isNull);
    });
  });

  group('managerArchiveText', () {
    test('hands over the data of a 1PUX, and nothing for a zip that is not a manager’s', () {
      final data = _fixture('onepassword-export.data.json');
      expect(managerArchiveText(_zip({'export.attributes': '{"version":3}', 'export.data': data, 'files/a__b.pdf': 'x'})), data);
      expect(managerArchiveText(_zip({'readme.txt': 'hello'})), isNull);
    });
  });

  test('reads a file that is not UTF-8 as Windows-1252, without damaging it', () {
    expect(decodeImportText(Uint8List.fromList([0x70, 0xE9, 0x2C, 0xA3])), 'pé,£');
  });

  test('names the files of a manager’s zip that no import takes', () {
    final zip = _zip({'export.data': '{}', 'files/doc__scan.pdf': 'x', 'export.attributes': '{}'});

    expect(managerArchiveLeftOut(zip), ['doc__scan.pdf']);
  });

  group('readManager', () {
    test('reads a Bitwarden export of every kind, with the ids it was given', () async {
      final preview = await _read(ManagerSource.bitwarden, _fixture('bitwarden.json'));

      expect((preview.logins.length, preview.cards.length, preview.identities.length, preview.notes.length), (2, 1, 1, 1));
      expect(preview.logins.first.password, 'correct-horse-battery');
      expect(preview.logins.first.accountId, preview.accounts.single.id);
      expect(preview.logins.first.addedAt, isNonZero);
      expect(preview.backupServices, isEmpty);
    });

    test('opens a password-protected Bitwarden export written elsewhere, only with its password', () async {
      final text = _fixture('bitwarden-encrypted.json');

      final preview = await _read(ManagerSource.bitwarden, text, password: 'correct horse battery staple');
      expect(preview.logins.single.name, 'Sealed Harbor');
      expect(preview.logins.single.password, 'anchor-chain-42');
      expect(preview.notes.single.title, 'Harbour master');

      await expectLater(_read(ManagerSource.bitwarden, text, password: 'not it'), _throwsCode(ImportErrorCode.badPassword));
      await expectLater(_read(ManagerSource.bitwarden, text), _throwsCode(ImportErrorCode.passwordRequired));
    });

    test('says an export the account’s key encrypted cannot be opened', () async {
      final text = jsonEncode({'encrypted': true, 'encKeyValidation_DO_NOT_EDIT': '2.a|b|c', 'data': 'x'});

      await expectLater(_read(ManagerSource.bitwarden, text, password: 'any'), _throwsCode(ImportErrorCode.bitwardenEncrypted));
    });

    test('reads LastPass, its secure notes as cards and identities', () async {
      final preview = await _read(ManagerSource.lastPass, _fixture('lastpass.csv'));

      expect((preview.logins.length, preview.cards.length, preview.identities.length), (2, 1, 2));
      expect(preview.cards.single.number, '4111111111111111');
    });

    test('reads a 1Password CSV and the data of a 1PUX, and lists the trashed item as left out', () async {
      final csv = await _read(ManagerSource.onePassword, _fixture('onepassword.csv'));
      expect(csv.logins.map((login) => login.name), ['Larkspur Mail', 'Plain site']);

      final pux = await _read(ManagerSource.onePassword, _fixture('onepassword-export.data.json'));
      expect((pux.logins.length, pux.cards.length, pux.identities.length), (1, 1, 2));
      expect(pux.skips.map((skip) => skip.reason), contains(SkipReason.trashed));
    });

    test('reads Proton Pass and Enpass, and says Proton Pass’s encrypted export has to be exported again', () async {
      expect((await _read(ManagerSource.protonPass, _fixture('proton-pass.json'))).logins, isNotEmpty);
      expect((await _read(ManagerSource.enpass, _fixture('enpass.json'))).logins, isNotEmpty);

      final encrypted = jsonEncode({'encrypted': true, 'version': '1.0.0', 'salt': 'c2FsdA==', 'data': '-----BEGIN PGP MESSAGE-----\nx'});
      await expectLater(_read(ManagerSource.protonPass, encrypted), _throwsCode(ImportErrorCode.protonEncrypted));
    });

    test('reads a CSV by the columns chosen, and by the guess without any', () async {
      const text = 'Site,Who,Secret\nGitHub,me,hunter2\nMail,me,pw\n';
      final columns = csvColumns(text);
      expect(columns.header, ['Site', 'Who', 'Secret']);
      expect(columns.suggested, {'name': 0, 'password': 2});

      final guessed = await _read(ManagerSource.genericCsv, text);
      expect(guessed.logins.map((login) => (login.name, login.password)), [('GitHub', 'hunter2'), ('Mail', 'pw')]);

      final chosen = await _read(ManagerSource.genericCsv, text, mapping: {'name': 0, 'username': 1, 'password': 2});
      expect(chosen.logins.map((login) => login.username), ['me', 'me']);

      await expectLater(_read(ManagerSource.genericCsv, text, mapping: {'name': 0}), _throwsCode(ImportErrorCode.unsupported));
      expect(mappingFields, containsAll(['name', 'url', 'username', 'password']));
    });

    test('meets the vault as the other imports do: a login it holds already is not added again', () async {
      final text = _fixture('lastpass.csv');
      final first = await _read(ManagerSource.lastPass, text);
      final held = [for (final login in first.logins) login.copyWith(id: 'mine-${login.id}')];

      var next = 100;
      final again = await readManager(ManagerSource.lastPass, text, newId: () => 'again-${next++}', now: 1700000000000);

      expect(newLogins(again, held, accounts: const [], mode: ImportMode.merge), isEmpty);
      expect(newLogins(again, const [], accounts: const [], mode: ImportMode.merge), hasLength(2));
    });
  });
}

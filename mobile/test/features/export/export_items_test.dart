import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/features/export/export_sheet.dart';
import 'package:kemlock/features/settings/prefs.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/json.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/models/vault_key.dart';
import 'package:kemlock/platform/files.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:kemlock/vault/attachment_store.dart';
import 'package:kemlock/vault/export_archive.dart';
import 'package:kemlock/vault/vault_export.dart';
import 'package:material_ui/material_ui.dart';

import '../../fakes/fake_attachments.dart';
import '../../fakes/fake_files.dart';
import '../../helpers/test_app.dart';
import '../../vault/contacts_fixture_inputs.dart';
import '../../vault/fast_kdf.dart';
import 'transfer_harness.dart';

const _account = OtpAccount(id: 'acc', issuer: 'GitHub', label: 'octocat', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);
const _key = VaultKey(
  id: 'k1',
  name: 'laptop',
  kind: KeyKind.ssh,
  algorithm: 'ed25519',
  privateKey: 'MC4CAQAwBQYDK2VwBCIEIA==',
  publicKey: 'MCowBQYDK2VwAyEA',
  origin: KeyOrigin.generated,
  addedAt: 1,
);
const _passkey = Passkey(
  id: 'p1',
  credentialId: 'AAECAwQFBgcICQoLDA0ODw',
  rpId: 'github.com',
  userHandle: 'dXNlcg',
  userName: 'octocat',
  privateKey: 'MIGHAgEAMBMGByqGSM49AgEG',
  addedAt: 2,
);

final _scan = Uint8List.fromList(utf8.encode('%PDF passport scan'));
final _photo = Uint8List.fromList(utf8.encode('jpeg bytes'));

void main() {
  late Directory scratch;
  late FakeAttachmentStore attachments;
  late FakeFiles files;
  late SecureNote note;

  setUp(() async {
    scratch = Directory.systemTemp.createTempSync('export');
    attachments = FakeAttachmentStore();
    files = FakeFiles();
    final scanKey = randomBytes(32);
    final photoKey = randomBytes(32);
    await attachments.write('test', 'f1', _scan, scanKey);
    await attachments.write('test', 'f2', _photo, photoKey);
    note = SecureNote(
      id: 'n1',
      title: 'Passport',
      text: 'In the drawer',
      addedAt: 3,
      attachments: [
        NoteAttachment(id: 'f1', name: 'scan.pdf', size: _scan.length, type: 'application/pdf', key: b64(scanKey), addedAt: 3),
        NoteAttachment(id: 'f2', name: 'photo.jpg', size: _photo.length, type: 'image/jpeg', key: b64(photoKey), addedAt: 3),
      ],
    );
  });
  tearDown(() async {
    // The sheet deletes its archive as it closes, without waiting for it; Windows
    // won't remove the folder while that delete is still under way
    for (var tries = 1; ; tries++) {
      try {
        return scratch.deleteSync(recursive: true);
      } on FileSystemException {
        if (tries == 40) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  });

  Future<ProviderContainer> open(WidgetTester tester, {List<SecureNote>? notes}) => openSheet(
    tester,
    showExportSheet,
    files: files,
    vault: RecordingVault(accounts: const [_account], keys: const [_key], notes: notes ?? [note], passkeys: const [_passkey]),
    overrides: [attachmentStoreProvider.overrideWithValue(attachments), exportScratchProvider.overrideWithValue(() async => scratch)],
  );

  /// Flips Include attached files, which an export offers when the vault has files: on at first for an encrypted export, off for a
  /// plain one.
  Future<void> toggleFiles(WidgetTester tester) => tapOn(tester, find.text(t('export.files.include')));

  /// Taps the button labelled [label] and waits for the file it saves. The export writes real files, and first waits for what the
  /// vault reads as it opens, which goes on only while the test pumps: real time and pumps take turns.
  Future<void> exportBy(WidgetTester tester, String label) async {
    final before = files.saved.length;
    await tester.runAsync(() => tester.tap(find.text(t(label))));
    for (var tries = 0; files.saved.length == before; tries++) {
      if (tries == 200) throw TestFailure('The export never finished');
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
  }

  /// Exports encrypted; the files go in unless [withFiles] is false, which switches them off first.
  Future<void> exportEncrypted(WidgetTester tester, {bool withFiles = true}) async {
    if (!withFiles) await toggleFiles(tester);
    await tester.enterText(fieldLabelled('export.field.password'), 'export password');
    await tester.enterText(fieldLabelled('export.field.confirm'), 'export password');
    await tester.pump();
    await tester.ensureVisible(find.text(t('export.button')));
    await tester.pumpAndSettle();
    await exportBy(tester, 'export.button');
  }

  Future<void> verify(WidgetTester tester) async {
    await tester.enterText(fieldLabelled('export.verify.field'), 'export password');
    await tester.pump();
    await tester.ensureVisible(find.text(t('export.verify.button')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text(t('export.verify.button')));
      // The files are opened in an isolate of their own
      await Future<void>.delayed(const Duration(milliseconds: 800));
    });
    await tester.pumpAndSettle();
  }

  testWidgets('counts each kind on the sheet', (tester) async {
    await open(tester);

    for (final (id, count) in [
      ('export.chip.accounts', 1),
      ('export.chip.keys', 1),
      ('export.chip.notes', 1),
      ('export.chip.files', 2),
      ('export.chip.passkeys', 1),
    ]) {
      expect(find.text(t(id, {'count': count})), findsOneWidget, reason: id);
    }
  });

  testWidgets('offers to include the files in an encrypted export, on at first, and in a plain one, off at first', (tester) async {
    await open(tester);

    final box = find.ancestor(of: find.text(t('export.files.include')), matching: find.byType(CheckRow));
    expect(find.text(t('export.files.include')), findsOneWidget);
    expect(find.text(t('export.files.includeHint')), findsOneWidget);
    expect(tester.widget<CheckRow>(box).value, isTrue);
    expect(find.text(t('export.files.plain')), findsNothing);

    await tapOn(tester, find.text(t('export.mode.plaintext')));

    // Behind the plain warning, with its own words: the files would be in the clear
    expect(find.text(t('export.files.include')), findsOneWidget);
    expect(find.text(t('export.files.plain')), findsOneWidget);
    expect(find.text(t('export.files.includeHint')), findsNothing);
    expect(tester.widget<CheckRow>(box).value, isFalse);
  });

  testWidgets('offers no choice of files in a vault that has none', (tester) async {
    await open(tester, notes: [note.copyWith(attachments: unset)]);

    expect(find.text(t('export.files.include')), findsNothing);
    await tapOn(tester, find.text(t('export.mode.plaintext')));
    expect(find.text(t('export.files.plain')), findsNothing);
  });

  testWidgets('exports an encrypted vault with attached files as JSON, with no files, when they are switched off', (tester) async {
    await open(tester);

    await exportEncrypted(tester, withFiles: false);

    final saved = files.saved.single;
    expect(saved.name, endsWith('.json'));
    expect(files.fromPath, isEmpty);
    expect(scratch.listSync(), isEmpty);
    // The note still names its files, which come in missing where nothing carries them
    final payload = await importVault(utf8.decode(saved.bytes), 'export password', deriveKey: fastKdf);
    expect(payload.notes.single, note);
  });

  testWidgets('exports a vault with attached files as a zip, from a path, with every item, as it is at first', (tester) async {
    await open(tester);

    await exportEncrypted(tester);

    final saved = files.saved.single;
    expect(saved.name, endsWith('.zip'));
    expect(saved.mimeType, 'application/zip');
    expect(files.fromPath, [saved.name]);
    final archive = readExportArchive(saved.bytes);
    // The files are the KMA1 files as the phone keeps them
    expect(archive.files['f1']!(), attachments.files['test']!['f1']!.sealed);
    expect(archive.files['f2']!(), attachments.files['test']!['f2']!.sealed);
    final payload = await importVault(archive.exportJson, 'export password', deriveKey: fastKdf);
    expect((payload.accounts.length, payload.keys.single, payload.notes.single, payload.passkeys.single), (1, _key, note, _passkey));
  });

  testWidgets('exports a vault without attached files as JSON, from bytes', (tester) async {
    await open(tester, notes: [note.copyWith(attachments: unset)]);
    await exportEncrypted(tester);

    final saved = files.saved.single;
    expect(saved.name, endsWith('.json'));
    expect(files.fromPath, isEmpty);
    final payload = await importVault(utf8.decode(saved.bytes), 'export password', deriveKey: fastKdf);
    expect(payload.notes.single.title, 'Passport');
  });

  testWidgets('the check counts every kind and every file', (tester) async {
    await open(tester);
    await exportEncrypted(tester);

    await verify(tester);

    expect(find.text(t('export.verify.ok', {'list': '1 account, 1 key, 1 note, 2 attached files, 1 passkey'})), findsOneWidget);
  });

  testWidgets('the check names no files when they were left out', (tester) async {
    await open(tester);
    await exportEncrypted(tester, withFiles: false);

    await verify(tester);

    expect(find.text(t('export.verify.ok', {'list': '1 account, 1 key, 1 note, 1 passkey'})), findsOneWidget);
  });

  testWidgets('the check fails, by name, for a file missing from the archive', (tester) async {
    await attachments.delete('test', 'f2');
    await open(tester);
    await exportEncrypted(tester);

    await verify(tester);

    expect(find.text(t('export.verify.missingFile', {'note': 'Passport', 'file': 'photo.jpg'})), findsOneWidget);
  });

  testWidgets('a plain export warns about private keys and passkeys, and leaves the files out unless they are included', (tester) async {
    await open(tester);
    await tapOn(tester, find.text(t('export.mode.plaintext')));

    expect(find.text(t('export.plaintext.warning.items', {'keys': 1, 'passkeys': 1, 'files': 0})), findsOneWidget);
    expect(t('export.plaintext.warning.items', {'keys': 1, 'passkeys': 1, 'files': 0}), contains('1 private key'));
    expect(files.saved, isEmpty);
    await tester.ensureVisible(find.text(t('export.plaintext.button')));
    await tester.pumpAndSettle();
    await exportBy(tester, 'export.plaintext.button');

    final saved = files.saved.single;
    // A JSON file, not an archive: no file leaves in the clear unless asked to, and nothing is built in the cache
    expect(saved.name, endsWith('.json'));
    expect(isExportArchive(saved.bytes), isFalse);
    expect(files.fromPath, isEmpty);
    expect(importVaultPlaintext(utf8.decode(saved.bytes)).keys.single.privateKey, _key.privateKey);
    expect(scratch.listSync(), isEmpty);
  });

  testWidgets('a plain export keeps the files out when the encrypted one’s switch was changed before switching', (tester) async {
    await open(tester);
    await toggleFiles(tester);
    await tapOn(tester, find.text(t('export.mode.plaintext')));
    await tester.ensureVisible(find.text(t('export.plaintext.button')));
    await tester.pumpAndSettle();
    await exportBy(tester, 'export.plaintext.button');

    final saved = files.saved.single;
    expect(saved.name, endsWith('.json'));
    expect(isExportArchive(saved.bytes), isFalse);
  });

  testWidgets('a plain export puts the files in a zip, decrypted, when they are included, and deletes the archive once saved', (
    tester,
  ) async {
    await open(tester);
    await tapOn(tester, find.text(t('export.mode.plaintext')));
    await toggleFiles(tester);
    expect(find.text(t('export.plaintext.warning.items', {'keys': 1, 'passkeys': 1, 'files': 2})), findsOneWidget);
    await tester.ensureVisible(find.text(t('export.plaintext.button')));
    await tester.pumpAndSettle();
    await exportBy(tester, 'export.plaintext.button');

    final saved = files.saved.single;
    expect(saved.name, endsWith('.zip'));
    expect(files.fromPath, [saved.name]);
    final archive = readExportArchive(saved.bytes);
    // The files as they were attached, in the clear
    expect(archive.files['f1']!(), _scan);
    expect(archive.files['f2']!(), _photo);
    expect(importVaultPlaintext(archive.exportJson).keys.single.privateKey, _key.privateKey);
    // Nothing in the clear stays in the cache
    expect(scratch.listSync(), isEmpty);
  });

  group('what counts as a backup', () {
    testWidgets('an encrypted export with its files counts', (tester) async {
      final container = await open(tester);

      await exportEncrypted(tester);

      expect(container.read(prefsProvider).lastBackupAt, testNow.millisecondsSinceEpoch);
    });

    testWidgets('an encrypted export that leaves the files out does not, and says so', (tester) async {
      final container = await open(tester);

      await exportEncrypted(tester, withFiles: false);

      expect(files.saved, hasLength(1));
      expect(container.read(prefsProvider).lastBackupAt, isNull);
      expect(find.text(t('export.files.leftOut')), findsOneWidget);
    });

    testWidgets('an encrypted export with a file this phone no longer holds does not, and says so', (tester) async {
      await attachments.delete('test', 'f2');
      final container = await open(tester);

      await exportEncrypted(tester);

      expect(files.saved.single.name, endsWith('.zip'));
      expect(container.read(prefsProvider).lastBackupAt, isNull);
      expect(find.text(t('export.files.missing', {'count': 1})), findsOneWidget);
    });

    testWidgets('a vault with no files needs none', (tester) async {
      final container = await open(tester, notes: [note.copyWith(attachments: unset)]);

      await exportEncrypted(tester);

      expect(container.read(prefsProvider).lastBackupAt, testNow.millisecondsSinceEpoch);
    });
  });

  group('the archive built in the cache', () {
    /// Taps the button labelled [id] and lets the export work on real
    /// files until the sheet is done with it: its button enabled again, or
    /// gone once the export was saved.
    Future<void> tapExport(WidgetTester tester, String id) async {
      final label = find.text(t(id));
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(label);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      final button = find.ancestor(of: label, matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton));
      bool busy() => button.evaluate().isNotEmpty && !tester.widget<ButtonStyleButton>(button).enabled;
      for (var tries = 0; tries < 4 || busy(); tries++) {
        if (tries == 200) throw TestFailure('The export never finished');
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }

    testWidgets('is gone when the save is cancelled, and a second try builds one again', (tester) async {
      await open(tester);
      await tester.enterText(fieldLabelled('export.field.password'), 'export password');
      await tester.enterText(fieldLabelled('export.field.confirm'), 'export password');
      await tester.pump();

      files.nextSave = const SaveCancelled();
      await tapExport(tester, 'export.button');
      expect(files.saved, isEmpty);
      expect(scratch.listSync(), isEmpty);

      await tapExport(tester, 'export.button');
      expect(files.saved.single.name, endsWith('.zip'));
      expect(scratch.listSync(), hasLength(1));
    });

    testWidgets('is gone when an encrypted save is cancelled', (tester) async {
      await open(tester);
      files.nextSave = const SaveCancelled();
      await tester.enterText(fieldLabelled('export.field.password'), 'export password');
      await tester.enterText(fieldLabelled('export.field.confirm'), 'export password');
      await tester.pump();

      await tapExport(tester, 'export.button');

      expect(files.saved, isEmpty);
      expect(scratch.listSync(), isEmpty);
    });

    testWidgets('stays, encrypted, for the check that it opens', (tester) async {
      await open(tester);
      await exportEncrypted(tester);

      expect(scratch.listSync(), hasLength(1));
      await verify(tester);
      expect(find.text(t('export.verify.missingFile', {'note': 'Passport', 'file': 'photo.jpg'})), findsNothing);
    });
  });

  // openspec: add-pgp-contacts, task 6.3
  group("other people's keys", () {
    final contacts = fixtureContacts();

    Future<void> openWith(WidgetTester tester) => openSheet(
      tester,
      showExportSheet,
      files: files,
      vault: RecordingVault(accounts: const [_account], contacts: contacts),
      overrides: [attachmentStoreProvider.overrideWithValue(attachments), exportScratchProvider.overrideWithValue(() async => scratch)],
    );

    testWidgets('are counted on the sheet', (tester) async {
      await openWith(tester);

      expect(find.text(t('export.chip.contacts', {'count': 2})), findsOneWidget);
    });

    testWidgets('are in the encrypted file, and the check that it opens counts them', (tester) async {
      await openWith(tester);
      await exportEncrypted(tester);

      final payload = await tester.runAsync(() => importVault(files.lastSavedText, 'export password', deriveKey: fastKdf));
      expect(payload!.contacts, contacts);
      await verify(tester);

      expect(find.text(t('export.verify.ok', {'list': '1 account, 2 keys of other people'})), findsOneWidget);
    });

    testWidgets('are in the plain file', (tester) async {
      await openWith(tester);
      await tapOn(tester, find.text(t('export.mode.plaintext')));
      await tester.ensureVisible(find.text(t('export.plaintext.button')));
      await tester.pumpAndSettle();
      await exportBy(tester, 'export.plaintext.button');

      expect(importVaultPlaintext(files.lastSavedText).contacts, contacts);
    });

    testWidgets('a vault without any shows no count of them, and its file has no such list', (tester) async {
      await openSheet(
        tester,
        showExportSheet,
        files: files,
        vault: RecordingVault(accounts: const [_account], keys: const [_key]),
      );

      expect(find.text(t('export.chip.contacts', {'count': 0})), findsNothing);
      await tapOn(tester, find.text(t('export.mode.plaintext')));
      await tester.ensureVisible(find.text(t('export.plaintext.button')));
      await tester.pumpAndSettle();
      await exportBy(tester, 'export.plaintext.button');

      expect((jsonDecode(files.lastSavedText) as Map<String, Object?>).keys, isNot(contains('contacts')));
    });
  });

  testWidgets('a vault of codes alone shows no items and exports as before', (tester) async {
    await openSheet(
      tester,
      showExportSheet,
      files: files,
      vault: RecordingVault(accounts: const [_account]),
    );

    expect(find.text(t('export.chip.keys', {'count': 0})), findsNothing);
    await tapOn(tester, find.text(t('export.mode.plaintext')));
    expect(find.text(t('export.plaintext.warning')), findsOneWidget);
  });

  // openspec: add-passwords, task 7.6
  testWidgets('counts the logins and exports them', (tester) async {
    const login = Login(id: 'l1', name: 'Larkspur Mail', username: 'ada', password: 'hunter2', addedAt: 0);
    await openSheet(
      tester,
      showExportSheet,
      files: files,
      vault: RecordingVault(
        accounts: const [_account],
        logins: const [
          login,
          Login(id: 'l2', name: 'Bank', password: '1234', addedAt: 0),
        ],
      ),
    );

    expect(find.text(t('export.chip.logins', {'count': 2})), findsOneWidget);
    await exportEncrypted(tester);

    final payload = await importVault(utf8.decode(files.saved.single.bytes), 'export password', deriveKey: fastKdf);
    expect(payload.logins.map((login) => login.id), ['l1', 'l2']);
  });

  group('the check compares what was easy to miss', () {
    const all = (
      accounts: 1,
      services: 0,
      keys: 0,
      notes: 0,
      files: 0,
      passkeys: 0,
      contacts: 0,
      logins: 1,
      cards: 1,
      identities: 1,
      onKey: 0,
    );
    late String exported;

    setUp(() async {
      exported = await exportVault(
        const [_account],
        const [],
        'export password',
        logins: const [Login(id: 'l1', name: 'Larkspur Mail', password: 'hunter2', addedAt: 0)],
        cards: const [PaymentCard(id: 'c1', name: 'Everyday Visa', number: '4111111111111111', addedAt: 0)],
        identities: const [Identity(id: 'i1', name: 'Me', addedAt: 0)],
        deriveKey: fastKdf,
      );
    });

    Future<void> check(WidgetTester tester, ExportedCounts counts) async {
      await pumpOnPage(
        tester,
        SingleChildScrollView(
          child: VerifyBackup(exported: exported, counts: counts),
        ),
        overrides: [fastExportKey],
      );
      await verify(tester);
    }

    testWidgets('a backup with every login, card and identity is verified, and they are named', (tester) async {
      await check(tester, all);
      expect(find.text(t('export.verify.ok', {'list': '1 account, 1 login, 1 card, 1 identity'})), findsOneWidget);
    });

    for (final (kind, counts) in [
      (
        'login',
        (accounts: 1, services: 0, keys: 0, notes: 0, files: 0, passkeys: 0, contacts: 0, logins: 2, cards: 1, identities: 1, onKey: 0),
      ),
      (
        'card',
        (accounts: 1, services: 0, keys: 0, notes: 0, files: 0, passkeys: 0, contacts: 0, logins: 1, cards: 2, identities: 1, onKey: 0),
      ),
      (
        'identity',
        (accounts: 1, services: 0, keys: 0, notes: 0, files: 0, passkeys: 0, contacts: 0, logins: 1, cards: 1, identities: 2, onKey: 0),
      ),
      (
        'code on a security key',
        (accounts: 1, services: 0, keys: 0, notes: 0, files: 0, passkeys: 0, contacts: 0, logins: 1, cards: 1, identities: 1, onKey: 1),
      ),
    ]) {
      testWidgets('a backup that lacks one $kind is not', (tester) async {
        await check(tester, counts);
        expect(find.textContaining('something is missing from it'), findsOneWidget);
        expect(find.textContaining('Verified'), findsNothing);
      });
    }
  });
}

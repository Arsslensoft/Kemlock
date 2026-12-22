// The Secret Key on this phone and the Emergency Sheet: entered typed or scanned, kept sealed in the vault, shown with its QR,
// saved and printed, and removed.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/secret_key.dart';
import 'package:kemlock/features/settings/auto_lock.dart';
import 'package:kemlock/features/sync/account/account_secret_key.dart';
import 'package:kemlock/features/sync/account/kemlock_secret_keys.dart';
import 'package:kemlock/features/sync/kemlock/km_account_changes.dart';
import 'package:kemlock/features/sync/kemlock/km_secret_key_entry.dart' show KmEmergencySheetText;
import 'package:kemlock/features/sync/kemlock_host_factory.dart';
import 'package:kemlock/platform/secret_clipboard.dart';
import 'package:kemlock/platform/secret_selection.dart';
import 'package:material_ui/material_ui.dart' show TextField, ValueKey;
import 'package:qr_flutter/qr_flutter.dart';

import '../../../fakes/fake_clipboard.dart';
import '../../../fakes/fake_files.dart';
import '../../../fakes/fake_owner_check.dart';
import '../../../fakes/fake_printer.dart';
import '../../../helpers/test_app.dart';
import '../../recovery/pdf_text.dart';
import '../sync_screen_kit.dart';
import 'account_kit.dart';

final _server = Uri.parse('https://kem.example.com');
const _profile = KmProfile(userId: accountUserId, email: accountEmail, secretKeyVersion: 1);

VaultKmSecretKeyStore _store(SyncSheetKit kit) => VaultKmSecretKeyStore(VaultKmValues(kit.vaultStore, kit.session));

Future<void> _tap(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(makeAccountOwner);

  testWidgets('an account with no Secret Key has nothing to enter or show', (tester) async {
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(
        profile: KmProfile(userId: accountUserId, email: accountEmail),
      ),
    );

    expect(find.text(t('kemlock.acct.secretKey.none')), findsOneWidget);
    expect(find.byKey(const ValueKey('secret-key-field')), findsNothing);
  });

  testWidgets('a phone without the key takes it typed, checks it and keeps it sealed in the vault', (tester) async {
    final key = KmSecretKey.generate();
    final kit = await openAccountWidget(tester, AccountRoutes(), () => const KemlockSecretKeySheet(profile: _profile));
    expect(find.text(t('kemlock.acct.secretKey.missing')), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), 'KL1-nonsense');
    await tester.pump();
    await _tap(tester, 'secret-key-store');
    expect(find.text(t('kemlock.acct.secretKey.problem.format')), findsOneWidget);
    expect(await _store(kit).loadSecretKey(_server, accountUserId), isNull);

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), key.format());
    await tester.pump();
    await _tap(tester, 'secret-key-store');

    expect((await _store(kit).loadSecretKey(_server, accountUserId))!.format(), key.format());
    expect(find.text(t('kemlock.acct.secretKey.stored')), findsOneWidget);
    expect(find.byKey(const ValueKey('secret-key-text')), findsOneWidget);
  });

  testWidgets('a scanned sheet of another account or server is refused and nothing is kept (L1)', (tester) async {
    final key = KmSecretKey.generate();
    final kit = await openAccountWidget(tester, AccountRoutes(), () => const KemlockSecretKeySheet(profile: _profile));
    String sheet({String server = 'https://kem.example.com', String email = accountEmail}) => KmEmergencySheetText(
      serverUrl: server,
      email: email,
      formattedSecretKey: key.format(),
      createdAt: DateTime.utc(2026, 12, 7),
    ).toQrUri().toString();

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), sheet(email: 'someone.else@example.com'));
    await tester.pump();
    await _tap(tester, 'secret-key-store');
    expect(find.text(t('kemlock.acct.secretKey.problem.mismatch')), findsOneWidget);
    expect(await _store(kit).loadSecretKey(_server, accountUserId), isNull);

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), sheet(server: 'https://other.example.com'));
    await tester.pump();
    await _tap(tester, 'secret-key-store');
    expect(find.text(t('kemlock.acct.secretKey.problem.mismatch')), findsOneWidget);
    expect(await _store(kit).loadSecretKey(_server, accountUserId), isNull);

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), sheet());
    await tester.pump();
    await _tap(tester, 'secret-key-store');
    expect((await _store(kit).loadSecretKey(_server, accountUserId))!.format(), key.format());
  });

  testWidgets('a key of the other version than the account has is refused', (tester) async {
    final kit = await openAccountWidget(tester, AccountRoutes(), () => const KemlockSecretKeySheet(profile: _profile));

    await tester.enterText(find.byKey(const ValueKey('secret-key-field')), KmSecretKeyV2.generate().format());
    await tester.pump();
    await _tap(tester, 'secret-key-store');

    expect(find.text(t('kemlock.acct.secretKey.problem.version')), findsOneWidget);
    expect(await _store(kit).loadSecretKeyV2(_server, accountUserId), isNull);
  });

  testWidgets('a held key is hidden until shown, then shown with the QR of the Emergency Sheet', (tester) async {
    final key = KmSecretKey.generate();
    final ownerCheck = FakeOwnerCheck();
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      overrides: [ownerCheck.asOverride],
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    expect(find.text(key.format()), findsNothing);
    expect(find.byType(QrImageView), findsNothing);
    await _tap(tester, 'secret-key-toggle');

    expect(ownerCheck.reasons, [t('kemlock.acct.secretKey.show.confirm')]);
    expect(find.text(key.format()), findsOneWidget);
    // QrImageView keeps its data private: the payload itself is KmSecretKeySheet.toQrUri's, which kemlock-core tests
    expect(find.byKey(const ValueKey('secret-key-qr')), findsOneWidget);

    // Hiding again needs no owner check
    await _tap(tester, 'secret-key-toggle');
    expect(ownerCheck.reasons, [t('kemlock.acct.secretKey.show.confirm')]);
    expect(find.text(key.format()), findsNothing);
  });

  testWidgets('copying asks the owner first, then writes the key to the sensitive clipboard', (tester) async {
    final key = KmSecretKey.generate();
    final ownerCheck = FakeOwnerCheck();
    final clipboard = FakeSensitiveClipboard();
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      overrides: [ownerCheck.asOverride, secretClipboardProvider.overrideWithValue(SecretClipboard(() => null, channel: clipboard))],
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    await _tap(tester, 'secret-key-copy');

    expect(ownerCheck.reasons, [t('kemlock.acct.secretKey.copy.confirm')]);
    expect(clipboard.copies.single.text, key.format());
  });

  testWidgets('saving writes the sheet as text through the file service', (tester) async {
    final key = KmSecretKey.generate();
    final files = FakeFiles();
    final ownerCheck = FakeOwnerCheck();
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      overrides: [files.asOverride, ownerCheck.asOverride],
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    await _tap(tester, 'secret-key-save');

    expect(ownerCheck.reasons, [t('kemlock.acct.secretKey.save.confirm')]);
    final saved = files.saved.single;
    expect(saved.name, 'kemlock-emergency-sheet.txt');
    final text = utf8.decode(saved.bytes);
    expect(text, contains('Secret Key: ${key.format()}'));
    expect(text, contains(accountEmail));
    expect(find.text(t('kemlock.acct.secretKey.saved')), findsOneWidget);
  });

  testWidgets('printing lays the sheet out with the key, the account and the server, holding auto-lock', (tester) async {
    final key = KmSecretKey.generate();
    final printer = FakePrinter(holds: AutoLockHolds());
    final ownerCheck = FakeOwnerCheck();
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      overrides: [autoLockHoldsProvider.overrideWithValue(printer.holds!), printer.asOverride, ownerCheck.asOverride],
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    await tester.ensureVisible(find.byKey(const ValueKey('secret-key-print')));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('secret-key-print')));
      // The fonts load from the asset bundle on the real event loop
      for (var i = 0; i < 100 && printer.jobs.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();

    expect(ownerCheck.reasons, [t('kemlock.acct.secretKey.print.confirm')]);
    final job = printer.jobs.single;
    expect(job.held, isTrue);
    final text = PdfText(job.pdf).pages.single.text;
    expect(text, contains(t('kemlock.acct.secretKey.sheet.title')));
    expect(text.replaceAll('\n', ''), contains(key.format()));
    expect(text, contains(accountEmail));
  });

  testWidgets('refusing the owner check prevents showing, copying, saving and printing the key', (tester) async {
    final key = KmSecretKey.generate();
    final ownerCheck = FakeOwnerCheck(passes: false);
    final clipboard = FakeSensitiveClipboard();
    final files = FakeFiles();
    final printer = FakePrinter(holds: AutoLockHolds());
    await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      overrides: [
        ownerCheck.asOverride,
        secretClipboardProvider.overrideWithValue(SecretClipboard(() => null, channel: clipboard)),
        files.asOverride,
        autoLockHoldsProvider.overrideWithValue(printer.holds!),
        printer.asOverride,
      ],
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    await _tap(tester, 'secret-key-toggle');
    expect(find.text(key.format()), findsNothing);
    expect(find.byType(QrImageView), findsNothing);

    await _tap(tester, 'secret-key-copy');
    expect(clipboard.copies, isEmpty);

    await _tap(tester, 'secret-key-save');
    expect(files.saved, isEmpty);
    expect(find.text(t('kemlock.acct.secretKey.saved')), findsNothing);

    await _tap(tester, 'secret-key-print');
    expect(printer.jobs, isEmpty);
    expect(files.saved, isEmpty);

    expect(ownerCheck.reasons, [
      t('kemlock.acct.secretKey.show.confirm'),
      t('kemlock.acct.secretKey.copy.confirm'),
      t('kemlock.acct.secretKey.save.confirm'),
      t('kemlock.acct.secretKey.print.confirm'),
    ]);
  });

  testWidgets('removing the key asks first, then forgets it on this phone', (tester) async {
    final key = KmSecretKey.generate();
    final kit = await openAccountWidget(
      tester,
      AccountRoutes(),
      () => const KemlockSecretKeySheet(profile: _profile),
      before: (kit) => _store(kit).saveSecretKey(_server, accountUserId, key),
    );

    await _tap(tester, 'secret-key-remove');
    expect(await _store(kit).loadSecretKey(_server, accountUserId), isNotNull, reason: 'asked first');
    await _tap(tester, 'secret-key-remove-confirm');

    expect(await _store(kit).loadSecretKey(_server, accountUserId), isNull);
    expect(find.text(t('kemlock.acct.secretKey.removed')), findsOneWidget);
    expect(find.text(t('kemlock.acct.secretKey.missing')), findsOneWidget);
  });

  testWidgets('secret key entry routes selection through the secret clipboard', (tester) async {
    await openAccountWidget(tester, AccountRoutes(), () => const KemlockSecretKeySheet(profile: _profile));

    final field = find.byKey(const ValueKey('secret-key-field'));
    expect(find.ancestor(of: field, matching: find.byType(SecretSelection)), findsOneWidget);
    expect(tester.widget<TextField>(field).contextMenuBuilder, secretTextMenu);
  });
}

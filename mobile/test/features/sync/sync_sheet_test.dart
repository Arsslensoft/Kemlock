// Turning sync of the vault's own entries on and off, and how it's going:
// SyncDialog in syncDialogs.test.tsx, and what the screen shows of
// SyncController.test.tsx.
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/features/sync/kemlock_setup.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_crypto.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/features/sync/sync_messages.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_models.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:kemlock/ui/ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../../vault/fast_kdf.dart';
import 'sync_screen_kit.dart';

final _path = folderPath(syncFile);

Future<SyncSheetKit> _open(WidgetTester tester, {bool syncHost = false}) async {
  final kit = SyncSheetKit();
  await kit.pump(tester, showSyncSheet, syncHost: syncHost);
  await kit.open(tester);
  return kit;
}

Future<void> _turnOn(WidgetTester tester, SyncSheetKit kit, {String url = folder, String passphrase = 'shared secret phrase'}) async {
  await kit.fillDav(tester, url: url);
  await tester.enterText(field(t('sync.field.passphrase')), passphrase);
  await tester.pump();
  await tapButton(tester, t('sync.connect'));
}

void main() {
  testWidgets('turns sync on with a new passphrase when the folder is empty', (tester) async {
    final kit = await _open(tester);
    expect(find.text(t('sync.title')), findsOneWidget);
    expect(find.text(t('sync.body')), findsOneWidget);

    await _turnOn(tester, kit);

    expect(find.text(t('sync.on.body', {'host': 'dav.example.com'})), findsOneWidget);
    final personal = kit.settings!.personal!;
    expect(personal.dav.url, folder);
    expect(personal.dav.username, 'me');
    expect(personal.file, syncFile);
    expect(personal.kdf, isNotNull);
    expect(unb64(personal.key), hasLength(32));
    // The key is derived from the passphrase and the new salt; the passphrase itself isn't kept
    expect(personal.key, b64(await deriveSyncKey('shared secret phrase', personal.kdf!, derive: fastKdf)));
    expect(personal.toJson().toString(), isNot(contains('shared secret phrase')));
  });

  testWidgets('a vault that was synced with Vaultwarden is offered the move to Klavidor Server, and syncs nowhere', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await kit.save(
      const SyncSettings(
        vaultwarden: VaultwardenTarget(
          server: 'https://vault.example.com',
          email: 'me@example.com',
          home: 'home-1',
          mode: VaultwardenMode.sealed,
        ),
      ),
    );
    await kit.open(tester);

    expect(find.text(t('kemlock.move.vw.offer')), findsOneWidget);
    expect(find.text(t('sync.body')), findsOneWidget, reason: 'sync is off: the sheet is the one that turns it on');
    expect(kit.settings!.syncsOwnEntries, isFalse);
  });

  testWidgets('WebDAV sync cannot be turned on while the vault’s entries are still in a Vaultwarden home', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await kit.save(
      const SyncSettings(
        vaultwarden: VaultwardenTarget(
          server: 'https://vault.example.com',
          email: 'me@example.com',
          home: 'home-1',
          mode: VaultwardenMode.sealed,
        ),
      ),
    );
    await kit.open(tester);

    await kit.fillDav(tester);
    await tester.enterText(field(t('sync.field.passphrase')), 'shared secret phrase');
    await tester.pump();

    expect(button(tester, t('sync.connect')).onPressed, isNull);
    expect(kit.settings!.personal, isNull);
    expect(kit.server.requests, isEmpty);
  });

  testWidgets('Next goes through the folder’s fields to the passphrase, also when it is scrolled out behind the buttons', (tester) async {
    await _open(tester);
    // A phone with its keyboard up
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 850);
    tester.view.viewInsets = const FakeViewPadding(bottom: 330);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    FocusNode focusOf(String id) =>
        tester.widget<EditableText>(find.descendant(of: field(t(id)), matching: find.byType(EditableText))).focusNode;

    await tester.ensureVisible(field(t('sync.field.url')));
    await tester.pumpAndSettle();
    await tester.tap(field(t('sync.field.url')));
    await tester.pumpAndSettle();
    for (final id in ['sync.field.username', 'sync.field.password', 'sync.field.passphrase']) {
      await tester.testTextInput.receiveAction(TextInputAction.next);
      await tester.pumpAndSettle();
      expect(focusOf(id).hasFocus, isTrue, reason: id);
    }
  });

  testWidgets('keeps the passphrase from the phone’s password manager and the keyboard’s learning', (tester) async {
    await _open(tester);

    final passphrase = tester.widget<TextField>(field(t('sync.field.passphrase')));
    // Null keeps it out of autofill, which the empty default doesn't
    expect(passphrase.autofillHints, isNull);
    expect(passphrase.enableIMEPersonalizedLearning, isFalse);
  });

  testWidgets('a certificate the phone refuses is not called an unreachable server', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet, overrides: [kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12')]);
    kit.server.respond = (request) async => throw http.ClientException('CERTIFICATE_VERIFY_FAILED');
    await kit.open(tester);

    await _turnOn(tester, kit);

    expect(find.text(t('sync.problem.certificate')), findsOneWidget);
    expect(find.text(t('sync.problem.network')), findsNothing);
    expect(kit.settings?.personal, isNull);
    // Shown with its fingerprint, and trusted only by the person's own tap, for that one server
    expect(find.text('AB12'), findsOneWidget);
    final pins = kit.container.read(certificatePinsProvider);
    expect(pins.pinFor(Uri.parse(folder)), isNull);
    await tapButton(tester, t('kemlock.cert.trust'));
    expect(pins.pinFor(Uri.parse(folder)), 'AB12');
    expect(pins.pinFor(Uri.parse('https://other.example.com/')), isNull);
    // Nothing was saved, as when the setup is left here: the certificate goes at the next start
    expect((CertificatePins(kit.kv)..sweep()).pinFor(Uri.parse(folder)), isNull);
  });

  testWidgets('a trusted certificate is shown with the connection, and can be taken back there', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    final pins = kit.container.read(certificatePinsProvider)..trust(Uri.parse(folder), 'AB12');
    await kit.save(
      SyncSettings(
        personal: SyncTarget(
          dav: const DavAccount(url: folder, username: 'me', password: 'app-pw'),
          file: syncFile,
          key: b64(randomBytes(32)),
        ),
      ),
    );
    await kit.open(tester);
    expect(find.text(t('kemlock.cert.trusted', {'host': 'dav.example.com'})), findsOneWidget);

    await tapButton(tester, t('kemlock.cert.forget'));

    expect(pins.trustedFor(Uri.parse(folder), 'AB12'), isNull);
    expect(find.text(t('kemlock.cert.trusted', {'host': 'dav.example.com'})), findsNothing);
  });

  testWidgets('a server whose certificate is the trusted one, and that doesn’t answer, is unreachable, not refused', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet, overrides: [kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12')]);
    kit.container.read(certificatePinsProvider).trust(Uri.parse(folder), 'ab12');
    kit.server.respond = (request) async => throw http.ClientException('timed out');
    await kit.open(tester);

    await _turnOn(tester, kit);

    expect(find.text(t('sync.problem.network')), findsOneWidget);
    expect(find.text(t('sync.problem.certificate')), findsNothing);
    expect(find.text(t('kemlock.cert.trust')), findsNothing);
  });

  testWidgets('joins an existing sync only with its passphrase', (tester) async {
    final kit = SyncSheetKit();
    final kdf = newKdf();
    kit.server.put(_path, await encryptSyncFile(const SyncDoc(), await deriveSyncKey('the right phrase', kdf, derive: fastKdf), kdf: kdf));
    await kit.pump(tester, showSyncSheet);
    await kit.open(tester);

    await _turnOn(tester, kit, passphrase: 'the wrong phrase');

    expect(find.text(t('sync.problem.key')), findsOneWidget);
    expect(kit.settings?.personal, isNull);

    await tester.enterText(field(t('sync.field.passphrase')), 'the right phrase');
    await tester.pump();
    await tapButton(tester, t('sync.connect'));

    expect(kit.settings?.personal?.kdf, kdf);
    expect(find.text(t('sync.problem.key')), findsNothing);
  });

  testWidgets('refuses a plain http address', (tester) async {
    final kit = await _open(tester);

    await _turnOn(tester, kit, url: 'http://nas.local/dav/');

    expect(find.text(t('sync.problem.insecure')), findsOneWidget);
    expect(kit.server.requests, isEmpty);
    expect(kit.settings?.personal, isNull);
  });

  testWidgets('turns sync off again', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);

    await tapButton(tester, t('sync.off'));
    await tapButton(tester, t('sync.off.confirm'));

    expect(kit.settings?.personal, isNull);
    expect(kit.settings?.spaces, isEmpty);
    expect(find.text(t('sync.connect')), findsOneWidget);
    expect(find.text(t('sync.on.hint')), findsNothing);
  });

  testWidgets('turning sync off asks first, and Cancel leaves it on', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);

    await tapButton(tester, t('sync.off'));
    await tapButton(tester, t('changePw.cancel'));

    expect(kit.settings?.personal, isNotNull);
  });

  testWidgets('asks for a passphrase of at least 8 characters', (tester) async {
    final kit = await _open(tester);

    await _turnOn(tester, kit, passphrase: 'seven77');

    expect(find.text(t('sync.error.shortPassphrase')), findsOneWidget);
    expect(kit.server.requests, isEmpty);
    expect(kit.settings?.personal, isNull);
  });

  testWidgets('turns on only once the folder, username and passphrase are in', (tester) async {
    final kit = await _open(tester);
    expect(button(tester, t('sync.connect')).enabled, isFalse);

    await tester.enterText(field(t('sync.field.url')), folder);
    await tester.enterText(field(t('sync.field.username')), '  ');
    await tester.enterText(field(t('sync.field.passphrase')), 'shared secret phrase');
    await tester.pump();
    expect(button(tester, t('sync.connect')).enabled, isFalse);

    // The app password may be empty, as some servers take none
    await tester.enterText(field(t('sync.field.username')), 'me');
    await tester.pump();
    expect(button(tester, t('sync.connect')).enabled, isTrue);
    expect(kit.settings?.personal, isNull);
  });

  testWidgets('won’t take a folder that holds a shared space’s file as the vault’s', (tester) async {
    final kit = SyncSheetKit();
    // A space's file is keyed with the space's key, not a passphrase, so it has no salt
    kit.server.put(_path, await encryptSyncFile(const SyncDoc(), randomBytes(32)));
    await kit.pump(tester, showSyncSheet);
    await kit.open(tester);

    await _turnOn(tester, kit);

    expect(find.text(t('sync.problem.format')), findsOneWidget);
    expect(kit.settings?.personal, isNull);
  });

  testWidgets('says the server refused the login, and keeps what was typed', (tester) async {
    final kit = await _open(tester);
    kit.server.respond = (request) async => http.Response('', 401);

    await _turnOn(tester, kit);

    expect(find.text(t('sync.problem.auth')), findsOneWidget);
    expect(tester.widget<TextField>(field(t('sync.field.url'))).controller?.text, folder);
    expect(button(tester, t('sync.connect')).enabled, isTrue);
  });

  testWidgets('shows how the last sync went', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);
    expect(find.text(t('sync.status.never')), findsOneWidget);
    expect(find.text(t('sync.on.hint')), findsOneWidget);

    final at = testNow.millisecondsSinceEpoch;
    kit.sync.setScopeStatus(personalScope, ScopeStatus(lastSyncAt: at));
    await tester.pump();
    final when = syncTime(tester.element(find.byType(SyncSheet)), at);
    expect(find.text(t('sync.status.synced', {'when': when})), findsOneWidget);
    expect(tester.widget<AppAlert>(find.byType(AppAlert)).severity, AlertSeverity.success);

    kit.sync.setScopeStatus(personalScope, ScopeStatus(lastSyncAt: at, problem: SyncProblem.auth));
    await tester.pump();
    expect(find.text(t('sync.problem.auth')), findsOneWidget);
    expect(tester.widget<AppAlert>(find.byType(AppAlert)).severity, AlertSeverity.error);
  });

  testWidgets('a sync file that is gone says so and offers to start it again from this device, or to wait', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);
    var requests = 0;
    kit.sync.onSyncRequest(({changed = false}) => requests++);

    kit.sync.setScopeStatus(personalScope, const ScopeStatus(problem: SyncProblem.missing));
    await tester.pump();

    expect(find.text(t('sync.problem.missing')), findsOneWidget);
    expect(find.text(t('sync.missing.body')), findsOneWidget);
    final restart = tester.widget<TextButton>(find.widgetWithText(TextButton, t('sync.missing.restart')));
    expect(
      restart.style?.foregroundColor?.resolve(const {}),
      tester.element(find.byType(SyncSheet)).palette.error,
      reason: 'other devices’ deletions may come back',
    );

    expect(find.text(t('sync.missing.waiting')), findsNothing);
    await tapButton(tester, t('sync.missing.wait'));
    expect(kit.sync.restartsFile(personalScope), isFalse);
    expect(requests, 0);
    expect(find.text(t('sync.missing.waiting')), findsOneWidget, reason: 'it says the file is looked for again');
    expect(find.text(t('sync.missing.wait')), findsNothing);

    // The restart asks first; cancelling decides nothing
    await tapButton(tester, t('sync.missing.restart'));
    expect(find.text(t('sync.missing.confirmTitle')), findsOneWidget);
    expect(kit.sync.restartsFile(personalScope), isFalse);
    await tapButton(tester, t('changePw.cancel'));
    expect(kit.sync.restartsFile(personalScope), isFalse);
    expect(requests, 0);

    await tapButton(tester, t('sync.missing.restart'));
    await tapButton(tester, t('sync.missing.confirm'));
    expect(kit.sync.restartsFile(personalScope), isTrue);
    expect(requests, 1);
  });

  testWidgets('the choice of a vanished sync file waits while offline mode is on', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);
    kit.sync.setScopeStatus(personalScope, const ScopeStatus(problem: SyncProblem.missing));
    await kit.setOffline(tester, true);

    expect(button(tester, t('sync.missing.restart')).onPressed, isNull);
    expect(button(tester, t('sync.missing.wait')).onPressed, isNull);
  });

  testWidgets('shows no such choice for another problem', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);

    kit.sync.setScopeStatus(personalScope, const ScopeStatus(problem: SyncProblem.older));
    await tester.pump();

    expect(find.text(t('sync.missing.restart')), findsNothing);
  });

  testWidgets('syncs now when asked, but not while a sync runs', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);
    var requests = 0;
    kit.sync.onSyncRequest(({changed = false}) => requests++);

    await tapButton(tester, t('sync.now'));
    expect(requests, 1);

    kit.sync.setRunning(true);
    await tester.pump();
    expect(button(tester, t('sync.now')).enabled, isFalse);
    expect(find.bySemanticsLabel(t('sync.running')), findsOneWidget);

    kit.sync.setRunning(false);
    await tester.pump();
    expect(button(tester, t('sync.now')).enabled, isTrue);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });

  testWidgets('closes', (tester) async {
    final kit = await _open(tester);
    await _turnOn(tester, kit);

    await tapButton(tester, t('export.close'));

    expect(find.byType(SyncSheet), findsNothing);
  });

  testWidgets('cancels without turning anything on', (tester) async {
    final kit = await _open(tester);
    await kit.fillDav(tester);

    await tapButton(tester, t('changePw.cancel'));

    expect(find.byType(SyncSheet), findsNothing);
    expect(kit.settings?.personal, isNull);
  });

  group('with sync running as in the app', () {
    testWidgets('uploads this device’s accounts once turned on, and says when', (tester) async {
      final kit = await _open(tester, syncHost: true);
      await kit.vault.applySynced(
        Lists(
          accounts: [OtpAccount(id: 'phone', issuer: 'GitHub', label: '', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1)],
        ),
      );

      await _turnOn(tester, kit);

      final key = unb64(kit.settings!.personal!.key);
      final remote = await decryptSyncFile(kit.server.files[_path]!.text, key);
      expect(remote.accounts.map((a) => a.id), ['phone']);
      final when = syncTime(tester.element(find.byType(SyncSheet)), testNow.millisecondsSinceEpoch);
      expect(find.text(t('sync.status.synced', {'when': when})), findsOneWidget);
    });

    testWidgets('reports a problem instead of syncing, and keeps the local accounts', (tester) async {
      final kit = await _open(tester, syncHost: true);
      final account = OtpAccount(id: 'phone', issuer: 'GitHub', label: '', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1);
      await kit.vault.applySynced(Lists(accounts: [account]));
      await _turnOn(tester, kit);

      kit.server.respond = (request) async => http.Response('', 401);
      await tapButton(tester, t('sync.now'));

      expect(find.text(t('sync.problem.auth')), findsOneWidget);
      expect(kit.container.read(syncProvider).status[personalScope]?.problem, SyncProblem.auth);
      expect(kit.vaultState.accounts.map((a) => a.id), ['phone']);
    });
  });

  // openspec: add-offline-mode, "Sync is paused" and "Setting up a server waits"
  group('while offline mode is on', () {
    testWidgets('setup says so and cannot connect', (tester) async {
      final kit = await _open(tester);
      await kit.setOffline(tester, true);

      expect(offlineAlert(t('sync.offline.setup')), findsOneWidget);
      await kit.fillDav(tester);
      await tester.enterText(field(t('sync.field.passphrase')), 'shared secret phrase');
      await tester.pump();
      expect(button(tester, t('sync.connect')).onPressed, isNull);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(kit.server.requests, isEmpty);
      expect(kit.settings?.personal, isNull);

      await kit.setOffline(tester, false);
      expect(offlineAlert(t('sync.offline.setup')), findsNothing);
      expect(button(tester, t('sync.connect')).onPressed, isNotNull);
    });

    testWidgets('a vault that syncs says sync is paused, keeps the last sync on show and cannot sync now', (tester) async {
      final kit = await _open(tester);
      await _turnOn(tester, kit);
      kit.sync.setScopeStatus(personalScope, ScopeStatus(lastSyncAt: testNow.millisecondsSinceEpoch));
      await kit.setOffline(tester, true);
      kit.server.requests.clear();

      expect(offlineAlert(t('sync.offline')), findsOneWidget);
      final when = syncTime(tester.element(find.byType(SyncSheet)), testNow.millisecondsSinceEpoch);
      expect(find.text(t('sync.status.synced', {'when': when})), findsOneWidget);
      expect(button(tester, t('sync.now')).onPressed, isNull);
      expect(button(tester, t('sync.off')).onPressed, isNotNull, reason: 'turning sync off needs no network');
      expect(kit.container.read(syncProvider).status[personalScope]?.problem, isNull);
      expect(kit.server.requests, isEmpty);
    });

    testWidgets('"Network settings" closes the sheet', (tester) async {
      final kit = await _open(tester);
      await kit.setOffline(tester, true);

      await tapButton(tester, t('offline.settings'));

      expect(find.byType(SyncSheet), findsNothing);
    });
  });
}

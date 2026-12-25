// "Sign in again" after the session ended, from the button of the sync sheet: it renews the sign-in of the account the
// vault syncs with. Any other account that signs in is ended, and nothing of it is kept: its session would be sent
// everything the vault holds.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:kemlock/features/sync/kemlock/km_sso.dart';
import 'package:kemlock/features/sync/kemlock_flow.dart';
import 'package:kemlock/features/sync/kemlock_setup.dart' show kemlockCertificateProbeProvider;
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/platform/browser_auth.dart';
import 'package:kemlock/platform/device_keys.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:kemlock/platform/push.dart';
import 'package:material_ui/material_ui.dart' show ValueKey;

import '../../../fakes/fake_device_keys.dart';
import '../../../fakes/fake_push_tokens.dart';
import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'fake_kemlock_accounts.dart';
import 'fake_kemlock_server.dart';

const _password = 'correct horse battery staple';

/// The account the fake server signs in, and another one a vault may sync with.
const _signsIn = '00000000-0000-4000-8000-000000000001';
const _another = '00000000-0000-4000-8000-00000000000a';
const _oldDevice = '00000000-0000-4000-8000-0000000000aa';

late KmTestAccount _account;

/// A browser sheet where someone is signed in already.
class _Browser implements KmBrowserAuth {
  @override
  Future<Uri?> authenticate(Uri url, {required String state}) async => Uri.parse('kemlock://sso?code=code-1&state=$state');

  @override
  Future<void> cancel() async {}
}

KemlockTarget _target(String accountId) => KemlockTarget(
  accountId: accountId,
  email: 'me@example.com',
  servers: const [KemlockServer(url: 'https://kem.example.com')],
  deviceId: _oldDevice,
);

/// What the vault keeps of the sign-in that ended.
Map<String, Object?> _kept(String accountId, String what) => {'accountId': accountId, 'what': what};

/// The sync sheet of a vault that syncs as [accountId], its session ended, after "Sign in again" and Continue.
/// With [clientFor], the clients are those, and the server's certificate is one the probe calls `AB12`.
Future<SyncSheetKit> _signInAgain(
  WidgetTester tester,
  FakeKemlockAccountServer server,
  String accountId, {
  http.Client Function(String? pin)? clientFor,
}) async {
  final kit = SyncSheetKit();
  await kit.pump(
    tester,
    showSyncSheet,
    // The fake server checks each proof's time against the real clock
    clock: DateTime.now,
    overrides: [
      pushTokensProvider.overrideWithValue(FakePushTokens.none()),
      browserAuthProvider.overrideWithValue(_Browser()),
      kemlockClientFactoryProvider.overrideWithValue(clientFor ?? ((pin) => server.client)),
      if (clientFor != null) kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12'),
      deviceKeysProvider.overrideWithValue(FakeDeviceKeys()),
      kemlockSetupPartsProvider.overrideWithValue(
        KmSetupParts(opaque: FakeKmOpaque(), deviceName: 'Klavidor on Pixel 9', deviceKind: 'kemlock-android', argon2: cheapArgon2),
      ),
    ],
  );
  await kit.save(SyncSettings(kemlock: _target(accountId)));
  for (final (key, what) in const [(keyKemlockSession, 'session'), (keyKemlockAccount, 'account'), (keyKemlockCache, 'cache')]) {
    await kit.vaultStore.saveEncryptedValue(key, _kept(accountId, what), kit.session);
  }
  await kit.open(tester);
  kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.sessionEnded));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.byKey(const ValueKey('kemlock-sign-in-again')));
  await tester.tap(find.byKey(const ValueKey('kemlock-sign-in-again')));
  await tester.pumpAndSettle();
  expect(find.byKey(const ValueKey('kemlock-create-account')), findsNothing, reason: 'there is no account to make here');
  // The address and email are filled in
  await tapButton(tester, t('kemlock.continue'));
  return kit;
}

Future<void> _typePassword(WidgetTester tester) async {
  await tester.enterText(field(t('kemlock.field.password')), _password);
  await tester.pump();
  await tapButton(tester, t('kemlock.signIn'));
}

/// The vault keeps everything it had of [accountId], and the sign-in of the other account was ended.
Future<void> _expectUntouched(SyncSheetKit kit, FakeKemlockAccountServer server, String accountId) async {
  expect(kit.settings?.kemlock?.accountId, accountId);
  expect(kit.settings?.kemlock?.deviceId, _oldDevice);
  for (final (key, what) in const [(keyKemlockSession, 'session'), (keyKemlockAccount, 'account'), (keyKemlockCache, 'cache')]) {
    expect(await kit.vaultStore.loadEncryptedValue(key, kit.session), _kept(accountId, what), reason: what);
  }
  expect(server.signedOut, [FakeKemlockServer.deviceId], reason: 'the new session, and not the old device');
}

String _refused() => t('kemlock.resume.other', {
  'email': 'other@example.com',
  'host': 'kem.example.com',
  'ownEmail': 'me@example.com',
  'ownHost': 'kem.example.com',
});

void main() {
  setUpAll(() async {
    _account = await KmTestAccount.create(_signsIn);
  });

  Future<FakeKemlockAccountServer> server() async {
    final server = FakeKemlockAccountServer(userId: _signsIn);
    await server.registerOpaque(_password, _account);
    return server;
  }

  testWidgets('the same account is signed in again, and the sheet goes back to sync', (tester) async {
    final fake = await server();
    final kit = await _signInAgain(tester, fake, _signsIn);
    await _typePassword(tester);

    expect(kit.settings?.kemlock?.accountId, _signsIn);
    expect(kit.settings?.kemlock?.deviceId, FakeKemlockServer.deviceId);
    expect(fake.signedOut, [_oldDevice]);
    // The sync sheet again, not the sign-in's last step
    expect(find.text(t('sync.now')), findsOneWidget);
    expect(find.text(t('kemlock.signIn')), findsNothing);
    // And it doesn't ask for the sign-in that was just made, while the sync that follows runs
    expect(find.byKey(const ValueKey('kemlock-sign-in-again')), findsNothing);
    expect(find.text(t('sync.problem.sessionEnded')), findsNothing);
  });

  testWidgets('a certificate trusted while signing in again is still trusted at the next start, the sign-in left there', (tester) async {
    final fake = await server();
    final refused = MockClient((request) async => throw const HandshakeException('CERTIFICATE_VERIFY_FAILED'));
    final kit = await _signInAgain(tester, fake, _signsIn, clientFor: (pin) => pin == 'AB12' ? fake.client : refused);
    final url = Uri.parse('https://kem.example.com');
    expect(CertificatePins(kit.kv).pinFor(url), isNull);

    await tapButton(tester, t('kemlock.cert.trust'));

    expect((CertificatePins(kit.kv)..sweep()).pinFor(url), 'AB12');
  });

  testWidgets('another account that signs in with a password is ended, and nothing of it is kept', (tester) async {
    final fake = await server()
      ..profileEmail = 'other@example.com';
    final kit = await _signInAgain(tester, fake, _another);
    await _typePassword(tester);

    expect(find.text(_refused()), findsOneWidget);
    await _expectUntouched(kit, fake, _another);
  });

  testWidgets('another account the browser is signed in as is ended before any key of it is made', (tester) async {
    final fake = await server()
      ..profileEmail = 'other@example.com'
      ..noKeys = true
      ..methods = {
        'methods': ['sso'],
        'sso': {'providerName': 'Example Co'},
      };
    final kit = await _signInAgain(tester, fake, _another);
    await tapButton(tester, t('kemlock.ways.sso', {'provider': 'Example Co'}));

    expect(find.text(_refused()), findsOneWidget);
    expect(fake.keyEnrolments, isEmpty);
    expect(fake.keyCopy, isNull);
    await _expectUntouched(kit, fake, _another);
  });
}

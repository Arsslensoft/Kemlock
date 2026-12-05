// Signing in again to the Vaultwarden account of a move, from the sheet the move offers when its session ended, against
// the fake server: the master password, a second step typed in, a wrong password, and that the session is stored and
// nothing is written to the server.
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/vaultwarden/vaultwarden_sign_in_sheet.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_access.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_api.dart';
import 'package:kemlock/features/sync/vaultwarden/vw_models.dart';

import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';
import 'fake_vaultwarden.dart';

List<Override> _overrides(FakeVaultwarden server) => [
  pinnedClientFactoryProvider.overrideWithValue((pin) => server.newClient()),
  vwKeyDerivationProvider.overrideWithValue(const CheapKeyDerivation()),
];

const _home = VaultwardenTarget(server: 'https://vault.example.com', email: 'me@example.com', home: 'home-1', mode: VaultwardenMode.sealed);

Future<(SyncSheetKit, FakeVaultwarden)> _open(WidgetTester tester, {Set<int> twoFactor = const {}}) async {
  final server = FakeVaultwarden()..twoFactor = twoFactor;
  await tester.runAsync(server.allowSignIn);
  final kit = SyncSheetKit();
  await kit.pump(tester, (context) => showVaultwardenSignIn(context), overrides: _overrides(server));
  await kit.save(const SyncSettings(vaultwarden: _home));
  await kit.open(tester);
  return (kit, server);
}

Future<VwCredentials?> _stored(SyncSheetKit kit) async {
  final value = await kit.vaultStore.loadEncryptedValue(keyVaultwardenSession, kit.session);
  return value is Map<String, Object?> ? VwCredentials.fromJson(value) : null;
}

Future<void> _type(WidgetTester tester, String password) async {
  await tester.enterText(field(t('kemlock.move.vw.password')), password);
  await tester.pump();
  await tapButton(tester, t('kemlock.move.vw.signIn'));
}

void main() {
  testWidgets('says which account it signs in to, and signs in with the master password', (tester) async {
    final (kit, server) = await _open(tester);
    expect(find.text(t('kemlock.move.vw.body', {'host': 'vault.example.com', 'email': 'me@example.com'})), findsOneWidget);

    await _type(tester, server.password);

    final credentials = await _stored(kit);
    expect(credentials?.userId, FakeVaultwarden.userId);
    expect(credentials!.toJson().toString(), isNot(contains(server.password)));
    expect(server.requests.where((request) => request.method != 'GET' && !request.url.path.startsWith('/identity')), isEmpty);
  });

  testWidgets('a wrong password is said, and nothing is stored', (tester) async {
    final (kit, _) = await _open(tester);

    await _type(tester, 'not the password');

    expect(find.text(t('kemlock.move.vw.problem.auth')), findsOneWidget);
    expect(await _stored(kit), isNull);
  });

  testWidgets('an authenticator code finishes the sign-in, and a wrong one is refused', (tester) async {
    final (kit, server) = await _open(tester, twoFactor: {VwTwoFactor.authenticator});

    await _type(tester, server.password);
    expect(find.text(t('kemlock.move.vw.step.title')), findsOneWidget);

    await tester.enterText(field(t('kemlock.move.vw.step.code')), '000000');
    await tester.pump();
    await tapButton(tester, t('kemlock.move.vw.signIn'));
    expect(find.text(t('kemlock.move.vw.problem.code')), findsOneWidget);
    expect(await _stored(kit), isNull);

    await tester.enterText(field(t('kemlock.move.vw.step.code')), server.twoFactorCode);
    await tester.pump();
    await tapButton(tester, t('kemlock.move.vw.signIn'));

    expect((await _stored(kit))?.userId, FakeVaultwarden.userId);
  });
}

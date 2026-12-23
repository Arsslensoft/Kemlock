// A renewal of the server's token that is still out when the vault locks.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/account/encoding.dart' show b64urlEncode;
import 'package:kemlock/features/sync/kemlock/km_device_key.dart' show SoftwareDeviceKey;
import 'package:kemlock/features/sync/kemlock/km_host.dart' show KmHost;
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:kemlock/features/sync/kemlock_host_factory.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_providers.dart';

import '../../fakes/fake_device_keys.dart';
import 'account/account_kit.dart' show accountTarget, accountUserId;
import 'kemlock/fake_kemlock_server.dart';
import 'sync_screen_kit.dart';

void main() {
  testWidgets('what a renewal gets after the lock is sealed, and nothing else is', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final values = VaultKmValues(kit.vaultStore, kit.session, sameVault: () => true);
      final renewal = Completer<void>();
      values.keepForRenewal(renewal.future);
      kit.session.wipe();

      await values.save(keyKemlockSession, {'token': 'next'});
      await expectLater(values.save('backmycodes_test_value', 1), throwsStateError);
      renewal.complete();
      await Future<void>.delayed(Duration.zero);
      await expectLater(values.save(keyKemlockSession, {'token': 'late'}), throwsStateError);

      final opened = await kit.vaultStore.unlockVault('pw');
      expect(await kit.vaultStore.loadEncryptedValue(keyKemlockSession, opened), {'token': 'next'});
    });
  });

  testWidgets('a lock calls what waits for the key before it is wiped, the sync’s host among it', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet, syncHost: true);
    final hooks = kit.container.read(beforeLockProvider);
    expect(hooks, hasLength(1));
    expect(kit.container.read(kemlockHostProvider)?.values, isA<VaultKmValues>().having((v) => v.sameVault?.call(), 'same vault', isTrue));
    bool? live;
    hooks.add(() => live = !sessionWiped(kit.session));

    kit.vault.lock();
    await tester.pumpAndSettle();

    expect(live, isTrue);
  });

  testWidgets('the hosts made for one vault send one renewal for one token', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final server = await _SignedIn.on(kit);
      // The later one renews first: the earlier one waits for no later host, reads the same token and asks with it
      final earlier = server.host();
      final later = server.host();
      final out = [server.signOut(later)];
      await server.asked();
      out.add(server.signOut(earlier));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(server.renewals, 1);

      server.answer();
      await Future.wait(out);
      expect(server.renewals, 1);
    });
  });

  testWidgets('a host that replaces another reads the session once the other’s renewal is saved', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final server = await _SignedIn.on(kit);
      final old = server.host();
      final next = server.host();
      final out = server.signOut(old);
      await server.asked();

      Object? read;
      final reading = next.values.load(keyKemlockSession).then((value) => read = value);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(read, isNull);

      server.answer();
      await reading;
      expect(KmSession.fromJson(read! as Map<String, Object?>).tokens.refresh, isNot(server.refresh));
      await out;
    });
  });

  testWidgets('a retired host is held until its renewal is saved, and no longer', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final server = await _SignedIn.on(kit);
      final renewing = server.host();
      final idle = server.host();
      final out = server.signOut(renewing);
      await server.asked();

      kmRetire(renewing);
      kmRetire(idle);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kmHostsOf(kit.session), [renewing]);

      server.answer();
      await out;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(kmHostsOf(kit.session), isEmpty);
    });
  });

  testWidgets('a lock leaves no host, and its tokens, behind', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet, syncHost: true);
    expect(kmHostsOf(kit.session), hasLength(1));

    kit.vault.lock();
    await tester.pumpAndSettle();

    expect(kmHostsOf(kit.session), isEmpty);
  });
}

/// The kit's vault signed in to a server that holds back its answer to a renewal, with an access token that ended.
class _SignedIn {
  _SignedIn(this.kit, this.server, this.refresh);

  static Future<_SignedIn> on(SyncSheetKit kit) async {
    final server = FakeKemlockServer(userId: accountUserId)..checkTokens = false;
    final key = SoftwareDeviceKey.generate();
    final tokens = server.issueTokens(FakeKemlockServer.thumbprint(key.publicJwk));
    final refresh = tokens['refreshToken']! as String;
    await kit.vaultStore.saveEncryptedValue(
      keyKemlockSession,
      KmSession(
        userId: accountUserId,
        deviceId: FakeKemlockServer.deviceId,
        tokens: KmTokens(access: tokens['accessToken']! as String, refresh: refresh, accessExpiresAt: 0, refreshExpiresAt: 1 << 50),
        deviceKey: {'protection': 'software', 'scalar': b64urlEncode(key.scalar)},
      ).toJson(),
      kit.session,
    );
    final signedIn = _SignedIn(kit, server, refresh);
    server.respond = (request) async {
      if (request.url.path.endsWith('/auth/token')) {
        signedIn.renewals++;
        await signedIn._answered.future;
      }
      return server.handle(request);
    };
    return signedIn;
  }

  final SyncSheetKit kit;
  final FakeKemlockServer server;

  /// The refresh token the session starts with.
  final String refresh;

  /// How many renewals reached the server.
  var renewals = 0;
  final _answered = Completer<void>();

  KmHost host() => makeKmHost(vault: kit.vaultStore, session: kit.session, clientFor: (_) => server.client, deviceKeys: FakeDeviceKeys());

  /// Turns the connection off, which renews first. Only the renewal matters here, not what the server then says.
  Future<void> signOut(KmHost host) => host.signOut(accountTarget).catchError((Object _) {});

  Future<void> asked() async {
    for (var i = 0; i < 400 && renewals == 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(renewals, 1);
  }

  void answer() => _answered.complete();
}

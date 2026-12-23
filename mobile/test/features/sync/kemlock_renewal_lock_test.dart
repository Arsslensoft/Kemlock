// A renewal of the server's token that is still out when the vault locks.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:kemlock/features/sync/kemlock_host_factory.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/vault/lock_safe_vault_store.dart';
import 'package:kemlock/vault/vault_providers.dart';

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

  testWidgets('a host that replaces another reads the session once the other’s renewal is saved', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, showSyncSheet);
    await tester.runAsync(() async {
      final renewal = Completer<void>();
      final old = VaultKmValues(kit.vaultStore, kit.session);
      final next = VaultKmValues(kit.vaultStore, kit.session, earlier: () => renewal.future);
      await old.save(keyKemlockSession, {'token': 'used'});

      Object? read;
      final reading = next.load(keyKemlockSession).then((value) => read = value);
      await Future<void>.delayed(Duration.zero);
      expect(read, isNull);
      await old.save(keyKemlockSession, {'token': 'next'});
      renewal.complete();
      await reading;
      expect(read, {'token': 'next'});
    });
  });
}

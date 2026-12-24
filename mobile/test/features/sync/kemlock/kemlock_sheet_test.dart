// The sheet of a vault that syncs with Klavidor Server (add-kemlock-server-sync,
// task 8.7): what it shows, what it asks after a run the removal guard stopped,
// and that Turn off signs out and keeps every entry.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import 'package:kemlock/features/sync/kemlock/km_cache.dart';
import 'package:kemlock/features/sync/kemlock/km_host.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock/km_move_record.dart';
import 'package:kemlock/features/sync/kemlock/km_session.dart';
import 'package:kemlock/features/sync/kemlock/km_sync.dart' show KmHeldItem;
import 'package:kemlock/features/sync/kemlock_held.dart';
import 'package:kemlock/features/sync/kemlock_host_factory.dart';
import 'package:kemlock/features/sync/kemlock_move.dart';
import 'package:kemlock/features/sync/kemlock_setup.dart';
import 'package:kemlock/features/sync/removal_guard.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_messages.dart';
import 'package:kemlock/features/sync/sync_sheet.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/platform/push.dart';
import 'package:material_ui/material_ui.dart';

import '../../../fakes/fake_push_tokens.dart';
import '../../../helpers/test_app.dart';
import '../sync_screen_kit.dart';

const _target = KemlockTarget(
  accountId: '00000000-0000-4000-8000-000000000001',
  email: 'me@example.com',
  servers: [KemlockServer(url: 'https://kem.example.com:8443')],
  deviceId: '00000000-0000-4000-8000-0000000000d1',
);

class _HeldHost extends Fake implements KmHost {
  var held = <KmHeldItem>[(id: 'item-1', kind: 'note', revision: 2, deleted: false, name: 'Door code', canKeep: true)];
  final kept = <String>[];

  @override
  Future<List<KmHeldItem>> heldItems() async => held;

  @override
  Future<void> keepHeld(KemlockTarget target, String id, {int? now, int? lastSyncAt}) async {
    kept.add(id);
    held = [];
  }
}

class _Values extends Fake implements KmVaultValues {
  final removed = <String>[];
  final stored = <String, Object?>{};

  @override
  void remove(String key) => removed.add(key);

  @override
  Future<Object?> load(String key) async => stored[key];

  @override
  Future<void> save(String key, Object? value) async => stored[key] = value;
}

class _RestoredHost extends Fake implements KmHost {
  final accepted = <String>[];

  @override
  final _Values values = _Values();

  @override
  Future<void> acceptRestored([String scope = kemlockScope]) async => accepted.add(scope);
}

/// A vault that syncs with Klavidor Server, its sheet open. [signedOut] records each sign-out the host is asked for.
Future<SyncSheetKit> _open(WidgetTester tester, {List<KemlockTarget>? signedOut, bool unreachable = false, FakePushTokens? phone}) async {
  final push = phone ?? FakePushTokens.apns();
  addTearDown(push.close);
  final kit = SyncSheetKit();
  await kit.pump(
    tester,
    showSyncSheet,
    overrides: [
      pushTokensProvider.overrideWithValue(push),
      // A server that can't be reached is asked about its certificate: without opening a socket
      kemlockCertificateProbeProvider.overrideWithValue((server) async => null),
      kemlockSignOutProvider.overrideWithValue((target) async {
        signedOut?.add(target);
        if (unreachable) throw StateError('no route to host');
      }),
    ],
  );
  await kit.save(const SyncSettings(kemlock: _target));
  await kit.open(tester);
  return kit;
}

/// Counts the sign-outs asked of the host that syncs.
class _SignOutHost extends Fake implements KmHost {
  final signedOut = <KemlockTarget>[];

  @override
  Future<void> signOut(KemlockTarget target) async => signedOut.add(target);
}

void main() {
  testWidgets('signing out goes through the host that syncs, so that their renewals are one', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(tester, (context) => Future<void>.value());
    final host = _SignOutHost();
    kit.container.read(kemlockHostProvider.notifier).set(host);

    await kit.container.read(kemlockSignOutProvider)(_target);

    expect(host.signedOut, [_target]);
  });

  testWidgets('says who is signed in and where, and that nothing has synced yet', (tester) async {
    await _open(tester);

    expect(find.text(t('kemlock.on.body', {'host': 'kem.example.com:8443', 'email': 'me@example.com'})), findsOneWidget);
    expect(find.text(t('sync.status.never')), findsOneWidget);
    expect(button(tester, t('sync.now')).onPressed, isNotNull);
    expect(find.text(t('kemlock.on.hint')), findsOneWidget);
  });

  testWidgets('shows when the last sync went through, and how many items it left alone', (tester) async {
    final kit = await _open(tester);

    kit.sync.setScopeStatus(kemlockScope, ScopeStatus(lastSyncAt: testNow.millisecondsSinceEpoch, count: 3));
    await tester.pumpAndSettle();

    final when = syncTime(tester.element(find.byType(SyncSheet)), testNow.millisecondsSinceEpoch);
    expect(find.text(t('sync.status.synced', {'when': when})), findsOneWidget);
    expect(find.text(t('kemlock.on.left', {'count': 3})), findsOneWidget);
  });

  testWidgets('says that attached files the server refused are still only on this phone', (tester) async {
    final kit = await _open(tester);

    kit.sync.setScopeStatus(kemlockScope, ScopeStatus(lastSyncAt: testNow.millisecondsSinceEpoch, unsent: 2));
    await tester.pumpAndSettle();

    expect(find.text(t('sync.unsent', {'count': 2})), findsOneWidget);
  });

  testWidgets('says why a sync stopped, in words, and that the session ended', (tester) async {
    final kit = await _open(tester);

    kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.sessionEnded));
    await tester.pumpAndSettle();

    expect(find.text(t('sync.problem.sessionEnded')), findsOneWidget);
    expect(find.text(t('kemlock.on.left', {'count': 0})), findsNothing);
  });

  testWidgets('asks before many removals, and passes the answer on', (tester) async {
    final kit = await _open(tester);
    kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.removals, count: 7));
    await tester.pumpAndSettle();

    expect(find.text(t('sync.removals.body', {'count': 7})), findsOneWidget);
    await tapButton(tester, t('sync.removals.keep'));

    expect(kit.sync.removalChoice, RemovalChoice.keep);
  });

  testWidgets('with offline mode on, says sync is paused, keeps the last sync on show and cannot sync now', (tester) async {
    final kit = await _open(tester);
    kit.sync.setScopeStatus(kemlockScope, ScopeStatus(lastSyncAt: testNow.millisecondsSinceEpoch));
    await kit.setOffline(tester, true);

    expect(offlineAlert(t('sync.offline')), findsOneWidget);
    expect(button(tester, t('sync.now')).onPressed, isNull);
    expect(button(tester, t('sync.off')).onPressed, isNotNull, reason: 'turning sync off needs no network here');
    expect(kit.container.read(syncProvider).status[kemlockScope]?.problem, isNull);
  });

  testWidgets('the push switch starts on, and turning it off is kept in the settings', (tester) async {
    final kit = await _open(tester);
    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, t('kemlock.push'))).value, isTrue);

    await tester.ensureVisible(find.text(t('kemlock.push')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('kemlock.push')));
    await tester.pumpAndSettle();

    expect(tester.widget<SwitchListTile>(find.widgetWithText(SwitchListTile, t('kemlock.push'))).value, isFalse);
    expect(kit.settings?.kemlock?.push, isFalse);
    expect(kit.settings?.kemlock?.toJson()['push'], false);
    expect(const SyncSettings(kemlock: _target).toJson()['kemlock'], isNot(contains('push')), reason: 'on is the default, and not written');
  });

  testWidgets('shows the items sync holds back, and keeps one', (tester) async {
    final kit = await _open(tester);
    final host = _HeldHost();
    kit.container.read(kemlockHostProvider.notifier).set(host);
    kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(count: 1));
    await tester.pumpAndSettle();

    expect(find.text(t('space.held.item', {'named': 'yes', 'name': 'Door code'})), findsOneWidget);
    await tester.ensureVisible(find.byKey(KemlockHeldSection.keepKey('item-1')));
    await tester.tap(find.byKey(KemlockHeldSection.keepKey('item-1')));
    await tester.pumpAndSettle();

    expect(host.kept, ['item-1']);
    expect(find.byKey(KemlockHeldSection.keepKey('item-1')), findsNothing);
  });

  group('a server that gave back an older copy', () {
    testWidgets('is taken as restored only once the person says so', (tester) async {
      final kit = await _open(tester);
      final host = _RestoredHost();
      kit.container.read(kemlockHostProvider.notifier).set(host);
      kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.kemlockOlder));
      await tester.pumpAndSettle();

      await tapButton(tester, t('kemlock.restored.choose'));
      await tapButton(tester, t('changePw.cancel'));
      expect(host.accepted, isEmpty);

      await tapButton(tester, t('kemlock.restored.choose'));
      await tapButton(tester, t('kemlock.restored.confirm'));
      expect(host.accepted, [kemlockScope]);
    });

    testWidgets('of a space, keeps what that space’s cache saw deleted and nothing else of it', (tester) async {
      const space = '5a5a5a5a-0000-4000-8000-000000000001';
      const item = '00000000-0000-4000-8000-0000000000aa';
      final kit = await _open(tester);
      final host = _RestoredHost();
      host.values.stored[kmSentKey(kmSpaceCacheKey(space))] = {
        item: [
          [4, ''],
        ],
      };
      host.values.stored[kmSpaceCacheKey(space)] = KmCache(
        cursor: '7',
        items: {item: const KmCachedItem(revision: 3, kind: 'otp', keyVersion: 1, hash: '', deletedAt: 1000)},
      ).toJson();
      kit.container.read(kemlockHostProvider.notifier).set(host);
      kit.sync.setScopeStatus(space, const ScopeStatus(problem: SyncProblem.kemlockOlder));
      await tester.pumpAndSettle();

      await tapButton(tester, t('kemlock.restored.choose'));
      await tapButton(tester, t('kemlock.restored.confirm'));

      final kept = KmCache.fromJson(host.values.stored[kmSpaceCacheKey(space)]);
      expect(kept.cursor, isNull);
      expect(kept.items, isEmpty);
      expect(kept.restoredDeletions, {item: 1000});
      expect(host.values.stored[kmSentKey(kmSpaceCacheKey(space))], isNull, reason: 'what was sent before the restore');
      expect(host.values.removed, isEmpty);
      expect(host.accepted, isEmpty);
    });

    testWidgets('a space whose chain was cut says what is left to do', (tester) async {
      const space = '5a5a5a5a-0000-4000-8000-000000000001';
      final kit = await _open(tester);
      kit.sync.setScopeStatus(space, const ScopeStatus(problem: SyncProblem.spaceCantBeChecked));
      await tester.pumpAndSettle();

      expect(find.textContaining('has to make the space again'), findsOneWidget);
    });

    testWidgets('is not offered for a space a former editor signed last, which it says what to do about', (tester) async {
      const space = '5a5a5a5a-0000-4000-8000-000000000001';
      final kit = await _open(tester);
      kit.sync.setScopeStatus(space, const ScopeStatus(problem: SyncProblem.kemlockOlder, formerSigner: true));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('kemlock-restored')), findsNothing);
      expect(find.text(t('sync.problem.spaceFormerSigner')), findsOneWidget);
    });

    testWidgets('is not offered for a server that only can’t be reached', (tester) async {
      final kit = await _open(tester);
      kit.sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.network));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('kemlock-restored')), findsNothing);
    });
  });

  group('Turn off', () {
    testWidgets('drops an unfinished move, so the vault’s own entries don’t wait for it', (tester) async {
      final kit = await _open(tester, signedOut: []);
      final record = KmMoveStore(VaultKmValues(kit.vaultStore, kit.session));
      await record.save(
        const KmMoveRecord(source: 'vaultwarden', server: 'https://vault.example.com', home: 'home-1', mode: 'sealed', startedAt: 1),
      );

      await tapButton(tester, t('sync.off'));
      await tapButton(tester, t('sync.off.confirm'));

      expect(await record.load(), isNull);
      expect(kit.container.read(kemlockMoveProvider).unfinished, isFalse);
    });

    testWidgets('signs this phone out, deletes the session, the account and the cache, removes the target and keeps every entry', (
      tester,
    ) async {
      final signedOut = <KemlockTarget>[];
      final kit = await _open(tester, signedOut: signedOut);
      for (final (i, name) in ['Larkspur Mail', 'Bank'].indexed) {
        await kit.vault.addLogin(Login(id: 'l$i', name: name, password: 'p$i', addedAt: 0));
      }
      for (final key in [keyKemlockSession, keyKemlockAccount, keyKemlockCache]) {
        await kit.vaultStore.saveEncryptedValue(key, {'sealed': key}, kit.session);
      }
      kit.sync.setScopeStatus(kemlockScope, ScopeStatus(lastSyncAt: testNow.millisecondsSinceEpoch));
      await tester.pumpAndSettle();

      await tapButton(tester, t('sync.off'));
      await tapButton(tester, t('sync.off.confirm'));

      expect(signedOut, [_target]);
      expect(kit.settings?.kemlock, isNull);
      for (final key in [keyKemlockSession, keyKemlockAccount, keyKemlockCache]) {
        expect(await kit.vaultStore.loadEncryptedValue(key, kit.session), isNull, reason: key);
      }
      expect(kit.vaultState.logins.map((login) => login.name), ['Larkspur Mail', 'Bank']);
      expect(kit.container.read(syncProvider).status, isNot(contains(kemlockScope)));
      expect(find.text(t('sync.connect')), findsOneWidget, reason: 'the setup is back');
    });

    testWidgets('goes on when the server can’t be reached: the phone signs out anyway', (tester) async {
      final signedOut = <KemlockTarget>[];
      final push = FakePushTokens.apns();
      final kit = await _open(tester, signedOut: signedOut, unreachable: true, phone: push);
      await kit.vaultStore.saveEncryptedValue(keyKemlockSession, {'tokens': 'x'}, kit.session);

      await tapButton(tester, t('sync.off'));
      await tapButton(tester, t('sync.off.confirm'));

      expect(signedOut, hasLength(1));
      expect(kit.settings?.kemlock, isNull);
      expect(await kit.vaultStore.loadEncryptedValue(keyKemlockSession, kit.session), isNull);
      expect(push.calls, contains('stop'), reason: 'the server that was not told would go on waking the phone');
    });

    testWidgets('leaves the push address to the phone’s other vaults', (tester) async {
      final push = FakePushTokens.apns();
      final kit = await _open(tester, phone: push);
      kit.kv.setItem('backmycodes_vault_config::other', '{}');

      await tapButton(tester, t('sync.off'));
      await tapButton(tester, t('sync.off.confirm'));

      expect(kit.settings?.kemlock, isNull);
      expect(push.calls, isNot(contains('stop')));
    });

    testWidgets('asks first, and Cancel leaves sync and the session as they are', (tester) async {
      final signedOut = <KemlockTarget>[];
      final kit = await _open(tester, signedOut: signedOut);
      await kit.vaultStore.saveEncryptedValue(keyKemlockSession, {'tokens': 'x'}, kit.session);

      await tapButton(tester, t('sync.off'));
      expect(find.text(t('sync.off.title')), findsOneWidget);
      await tapButton(tester, t('changePw.cancel'));

      expect(signedOut, isEmpty);
      expect(kit.settings?.kemlock, _target);
      expect(await kit.vaultStore.loadEncryptedValue(keyKemlockSession, kit.session), {'tokens': 'x'});
    });

    testWidgets('leaves WebDAV spaces and the other sealed values alone', (tester) async {
      final kit = await _open(tester);
      await kit.vaultStore.saveEncryptedValue(keyOtherSealed, {'a': 1}, kit.session);

      await tapButton(tester, t('sync.off'));
      await tapButton(tester, t('sync.off.confirm'));

      expect(await kit.vaultStore.loadEncryptedValue(keyOtherSealed, kit.session), {'a': 1});
    });
  });
}

/// A sealed value of another feature, which turning Klavidor Server sync off must not touch.
const keyOtherSealed = 'backmycodes_another_feature';

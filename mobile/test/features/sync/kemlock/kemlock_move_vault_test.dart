// The vault a move to Klavidor Server reads and writes: the one it started in, with what was changed meanwhile kept.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock_move.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/vault_controller.dart';

import '../sync_screen_kit.dart';

const _held = OtpAccount(id: 'a1', issuer: 'Orbit', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1);
const _added = OtpAccount(id: 'a2', issuer: 'Delta', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 2);

/// An open vault holding [_held], and a move's way into it.
Future<(SyncSheetKit, KmMoveVault)> _start(WidgetTester tester) async {
  final kit = SyncSheetKit();
  await kit.pump(tester, (context) async {});
  await kit.vault.applySynced(const Lists(accounts: [_held]));
  final moving = KmMoveVault(session: kit.session, controller: kit.vault, read: () => kit.container.read(vaultControllerProvider));
  return (kit, moving);
}

void main() {
  testWidgets('takes the old store’s result when nothing changed meanwhile', (tester) async {
    final (kit, moving) = await _start(tester);
    moving.lists();

    await moving.apply(const SyncDoc(accounts: [_held, _added]));

    expect([for (final account in kit.vaultState.accounts) account.id], ['a1', 'a2']);
  });

  testWidgets('an entry added while the old store was read is kept, and the result is refused', (tester) async {
    final (kit, moving) = await _start(tester);
    moving.lists();
    await kit.vault.applySynced(const Lists(accounts: [_held, _added]));

    await expectLater(moving.apply(const SyncDoc(accounts: [_held])), throwsA(isA<KmMoveEdited>()));

    expect([for (final account in kit.vaultState.accounts) account.id], ['a1', 'a2']);
  });

  testWidgets('a move that was dropped, or whose account is another now, writes nothing more', (tester) async {
    final (kit, _) = await _start(tester);
    KemlockTarget target(String account) => KemlockTarget(
      accountId: account,
      email: 'ada@example.org',
      servers: const [KemlockServer(url: 'https://sync.example.com', role: KemlockServer.home)],
      deviceId: '11111111-1111-4111-8111-111111111111',
    );
    await kit.save(noSync.copyWith(kemlock: target('account-a')));
    final move = kit.container.read(kemlockMoveProvider.notifier);
    // The first read of the notifier loads the record on a timer of its own
    await tester.pump(Duration.zero);
    final stillWanted = move.stillWanted('account-a');
    stillWanted();

    await kit.save(noSync.copyWith(kemlock: target('account-b')));
    expect(stillWanted, throwsStateError);

    await kit.save(noSync.copyWith(kemlock: target('account-a')));
    stillWanted();
    move.forget();
    expect(stillWanted, throwsStateError);
  });

  test('a step whose result was refused runs again, three times in all', () async {
    var runs = 0;
    expect(
      await kmAgainWhenEdited(() async {
        if (++runs < 3) throw const KmMoveEdited();
        return runs;
      }),
      3,
    );

    runs = 0;
    await expectLater(
      kmAgainWhenEdited<void>(() async {
        runs++;
        throw const KmMoveEdited();
      }),
      throwsA(isA<KmMoveEdited>()),
    );
    expect(runs, 3);
  });

  testWidgets('nothing is read or written once the vault locked', (tester) async {
    final (kit, moving) = await _start(tester);
    moving.lists();

    kit.vault.lock();

    await expectLater(moving.apply(const SyncDoc()), throwsStateError);
    expect(moving.lists, throwsStateError);
    final opened = (await tester.runAsync(() => kit.vaultStore.unlockVault('pw')))!;
    expect(await kit.vaultStore.loadAccounts(opened), hasLength(1));
  });
}

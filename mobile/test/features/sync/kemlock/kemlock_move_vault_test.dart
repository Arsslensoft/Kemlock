// The vault a move to Kemlock Server reads and writes: the one it started in, with what was changed meanwhile kept.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock_move.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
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

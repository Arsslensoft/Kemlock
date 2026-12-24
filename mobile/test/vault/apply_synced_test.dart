// What the vault takes of a sync's merge and of a removal, when both write its lists.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/sync_merge.dart';
import 'package:kemlock/models/otp_account.dart';

import '../features/sync/sync_screen_kit.dart';

const _mine = OtpAccount(id: 'mine', issuer: 'Orbit', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1);
const _shared = OtpAccount(id: 'shared', issuer: 'Delta', label: 'us', secret: 'JBSWY3DPEHPK3PXP', spaceId: 'fam', addedAt: 2);

Future<SyncSheetKit> _open(WidgetTester tester) async {
  final kit = SyncSheetKit();
  await kit.pump(tester, (context) async {});
  return kit;
}

List<String> _ids(SyncSheetKit kit) => [for (final account in kit.vaultState.accounts) account.id];

void main() {
  testWidgets('a removal asked while a sync is written keeps what the sync brought', (tester) async {
    final kit = await _open(tester);

    final merged = kit.vault.applySynced(const Lists(accounts: [_mine, _shared]));
    final removed = kit.vault.applyChange((lists) => applyScope(lists, 'fam', const Lists()));

    expect(await merged, isTrue);
    expect(await removed, isTrue);
    expect(_ids(kit), ['mine']);
  });

  testWidgets('takes nothing of a merge made from lists the vault no longer holds', (tester) async {
    final kit = await _open(tester);
    await kit.vault.applySynced(const Lists(accounts: [_mine]));
    final read = kit.vaultState.lists;
    await kit.vault.applySynced(const Lists(accounts: [_mine, _shared]));

    expect(await kit.vault.applySynced(const Lists(), read), isFalse);
    expect(_ids(kit), ['mine', 'shared']);
  });

  testWidgets('says a merge wasn’t taken once the vault locked', (tester) async {
    final kit = await _open(tester);
    final merged = kit.vault.applySynced(const Lists(accounts: [_mine]));
    kit.vault.lock();

    expect(await merged, isFalse);
  });
}

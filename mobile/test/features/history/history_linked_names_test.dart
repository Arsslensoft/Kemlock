// A link in an item's earlier version is said by the other item's name, never by its id.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/history/item_history_section.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:kemlock_core/models/item_history.dart';

void main() {
  const vault = VaultState(
    vault: VaultInfo(id: 'v'),
    phase: VaultPhase.unlocked,
    accounts: [OtpAccount(id: 'a1', issuer: 'GitHub', label: 'me', secret: 'S', addedAt: 1)],
  );

  test('a linked code is named, and one that is gone is said so', () {
    final change = namedLink(
      const VersionChange(key: 'accountId', kind: ChangeKind.changed, before: 'deadbeef', after: 'a1', secret: false),
      vault,
      gone: 'gone',
    );

    expect((change.before, change.after), ('gone', 'GitHub'));
  });

  test('any other field is as it was', () {
    const change = VersionChange(key: 'username', kind: ChangeKind.changed, before: 'a1', after: 'b', secret: false);

    expect(namedLink(change, vault, gone: 'gone'), same(change));
  });
}

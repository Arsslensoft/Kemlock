import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/backup/backup_status.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/vault_controller.dart';

void main() {
  group('entriesSince', () {
    test('counts everything when there has never been a backup', () {
      expect(entriesSince([1, 2, 3], null), 3);
    });

    test('counts only what was added after the backup', () {
      expect(entriesSince([100, 300, 200, 400], 250), 2);
    });

    test('treats something added at the very moment of the backup as backed up', () {
      expect(entriesSince([250], 250), 0);
    });

    test('counts items of every kind, without the Trash', () {
      const state = VaultState(
        vault: VaultInfo(id: 'v'),
        phase: VaultPhase.unlocked,
        accounts: [OtpAccount(id: 'a', issuer: 'A', label: '', secret: 'S', addedAt: 1)],
        logins: [
          Login(id: 'l', name: 'L', addedAt: 2),
          Login(id: 't', name: 'T', addedAt: 3, trashedAt: 4),
        ],
      );
      expect(addedTimes(state), [1, 2]);
    });
  });
}

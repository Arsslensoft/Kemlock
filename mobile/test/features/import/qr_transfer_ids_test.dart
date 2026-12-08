import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/qr_transfer_ids.dart';
import 'package:kemlock/models/backup_service.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/qr_transfer.dart';

const _held = OtpAccount(id: 'a1', issuer: 'GitHub', label: 'me', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0);

OtpAccount _code(String id, String secret) => OtpAccount(id: id, issuer: 'Site $id', label: 'me', secret: secret, addedAt: 0);

QrTransfer _transfer({List<OtpAccount> accounts = const [], List<BackupService> services = const [], List<Login> logins = const []}) =>
    QrTransfer(accounts: accounts, backupServices: services, logins: logins, version: 2);

void main() {
  test('gives a code a new id when the vault holds another code under it, and its login follows', () {
    final transfer = _transfer(
      accounts: [_code('a1', 'GEZDGNBVGY3TQOJQ')],
      logins: const [Login(id: 'l1', name: 'Mail', password: 'p', accountId: 'a1', addedAt: 0)],
    );

    final result = withIdsFor(transfer, accounts: const [_held], services: const []);

    expect(result.accounts.single.id, isNot('a1'));
    expect(result.accounts.single.secret, 'GEZDGNBVGY3TQOJQ');
    expect(result.logins.single.accountId, result.accounts.single.id);
  });

  test('points a login at the code the vault holds already, whatever id it has', () {
    final transfer = _transfer(
      accounts: [_code('x9', _held.secret)],
      logins: const [Login(id: 'l1', name: 'Mail', password: 'p', accountId: 'x9', addedAt: 0)],
    );

    final result = withIdsFor(transfer, accounts: const [_held], services: const []);

    expect(result.logins.single.accountId, 'a1');
    expect(result.accounts.single.id, 'x9');
  });

  test('gives a backup service a new id when the vault holds another list under it', () {
    final held = BackupService(
      id: 's1',
      serviceName: 'GitLab',
      codes: const [BackupCode(code: 'aaaa')],
      addedAt: 0,
    );
    final other = BackupService(
      id: 's1',
      serviceName: 'GitLab',
      codes: const [BackupCode(code: 'bbbb')],
      addedAt: 0,
    );
    final same = BackupService(
      id: 's1',
      serviceName: 'GitLab',
      codes: const [BackupCode(code: 'aaaa')],
      addedAt: 0,
    );

    expect(
      withIdsFor(
        _transfer(services: [other]),
        accounts: const [],
        services: [held],
      ).backupServices.single.id,
      isNot('s1'),
    );
    expect(
      withIdsFor(
        _transfer(services: [same]),
        accounts: const [],
        services: [held],
      ).backupServices.single.id,
      's1',
    );
  });

  test('returns a transfer that clashes with nothing as it was', () {
    final transfer = _transfer(accounts: [_code('b2', 'GEZDGNBVGY3TQOJQ')]);

    expect(identical(withIdsFor(transfer, accounts: const [_held], services: const []), transfer), isTrue);
  });
}

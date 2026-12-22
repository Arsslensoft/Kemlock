import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/import_merge.dart';
import 'package:kemlock/features/import/qr_transfer_ids.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/vault/qr_transfer.dart';
import 'package:kemlock_core/models/item_link.dart';

const _first = '11111111-1111-4111-8111-111111111111';
const _second = '22222222-2222-4222-8222-222222222222';
const _fresh = '33333333-3333-4333-8333-333333333333';

OtpAccount _code(String id, String secret) => OtpAccount(id: id, issuer: 'GitHub', label: 'me', secret: secret, addedAt: 0);

Login _login(String id, String accountId) =>
    Login(id: id, name: id, username: id, password: 'p', accountId: accountId, links: [ItemLink(accountId)], addedAt: 0);

/// Two logins whose codes share a secret, so only the first code comes in.
final _twins = (accounts: [_code(_first, 'AAAA'), _code(_second, 'AAAA')], logins: [_login('l1', _first), _login('l2', _second)]);

/// A login whose code has the id the vault holds another code under.
final _clash = (accounts: [_code(_first, 'CCCC')], logins: [_login('l1', _first)]);
final _held = _code(_first, 'BBBB');

ImportPreview _preview(List<OtpAccount> accounts, List<Login> logins) =>
    ImportPreview(accounts: accounts, backupServices: const [], logins: logins);

/// The code each login names, by `accountId` and by its links.
List<(String?, String)> _named(List<Login> logins) => [for (final login in logins) (login.accountId, login.links.ids.join(' '))];

void main() {
  group('a file import', () {
    List<Login> imported(ImportPreview preview, List<OtpAccount> vault) {
      final merged = mergeImport(preview, accounts: vault, services: const [], mode: ImportMode.merge, newId: () => _fresh);
      return newLogins(preview.relinked(merged.accountIds), const [], accounts: vault, mode: ImportMode.merge);
    }

    test('points both logins at the one code two entries of one secret become', () {
      final logins = imported(_preview(_twins.accounts, _twins.logins), const []);

      expect(_named(logins), [(_first, _first), (_first, _first)]);
    });

    test('points a login at its code’s new id, not at the vault’s other code', () {
      final logins = imported(_preview(_clash.accounts, _clash.logins), [_held]);

      expect(_named(logins), [(_fresh, _fresh)]);
    });

    test('moves the links of the other items and of the codes it adds', () {
      final preview = ImportPreview(
        accounts: [
          _code(_first, 'AAAA'),
          _code(_second, 'AAAA'),
          _code('44444444-4444-4444-8444-444444444444', 'DDDD').copyWith(links: const [ItemLink(_second)]),
        ],
        backupServices: const [],
        notes: const [
          SecureNote(id: 'n1', title: 'n', links: [ItemLink(_first), ItemLink(_second)], addedAt: 0),
        ],
      );

      final merged = mergeImport(preview, accounts: const [], services: const [], mode: ImportMode.merge);

      expect(merged.accounts.last.links.ids, {_first});
      expect(preview.relinked(merged.accountIds).notes.single.links, const [ItemLink(_first)]);
    });
  });

  // As the KeePass sheet does: the logins that come in, then the codes of those, then the logins moved
  group('a KeePass import', () {
    List<Login> imported(List<OtpAccount> accounts, List<Login> logins, List<OtpAccount> vault) {
      final added = newLogins(_preview(accounts, logins), const [], accounts: vault, mode: ImportMode.merge);
      final codes = _preview(accounts, const []);
      final merged = mergeImport(codes, accounts: vault, services: const [], mode: ImportMode.merge, newId: () => _fresh);
      return movedLogins(added, merged.accountIds);
    }

    test('points both logins at the one code two entries of one secret become', () {
      expect(_named(imported(_twins.accounts, _twins.logins, const [])), [(_first, _first), (_first, _first)]);
    });

    test('points a login at its code’s new id, not at the vault’s other code', () {
      expect(_named(imported(_clash.accounts, _clash.logins, [_held])), [(_fresh, _fresh)]);
    });
  });

  group('a QR transfer', () {
    List<Login> imported(List<OtpAccount> accounts, List<Login> logins, List<OtpAccount> vault) {
      final scanned = QrTransfer(accounts: accounts, backupServices: const [], logins: logins, version: 2);
      final transfer = withIdsFor(scanned, accounts: vault, services: const []);
      final preview = _preview(transfer.accounts, transfer.logins);
      final merged = mergeImport(preview, accounts: vault, services: const [], mode: ImportMode.merge);
      return newLogins(preview.relinked(merged.accountIds), const [], accounts: vault, mode: ImportMode.merge);
    }

    test('points both logins at the one code two codes of one secret become', () {
      expect(_named(imported(_twins.accounts, _twins.logins, const [])), [(_first, _first), (_first, _first)]);
    });

    test('moves a login and its link to its code’s new id', () {
      final logins = imported(_clash.accounts, _clash.logins, [_held]);

      final id = logins.single.accountId!;
      expect(id, isNot(_first));
      expect(logins.single.links.ids, {id});
    });
  });
}

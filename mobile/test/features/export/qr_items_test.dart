import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/qr_items.dart';
import 'package:kemlock/features/export/space_export.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/models/contact.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/passkey.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/secure_note.dart';
import 'package:kemlock/models/vault_file.dart';
import 'package:kemlock/vault/vault_controller.dart';

const _own = Login(id: 'l1', name: 'Mine', password: 'p', addedAt: 0);
const _inSpace = Login(id: 'l2', name: 'Shared', password: 'p', spaceId: 'locked', addedAt: 0);
const _card = PaymentCard(id: 'c1', name: 'Visa', addedAt: 0);
const _contact = Contact(id: 'k1', name: 'Grace', publicKey: 'AAAA', source: ContactSource.qr, addedAt: 0);

const _file = VaultFile(
  id: 'f1',
  name: 'Passport',
  file: NoteAttachment(id: 'a', name: 'p.pdf', size: 1, key: 'k', addedAt: 0),
  addedAt: 0,
);

const _passkey = Passkey(
  id: 'p1',
  credentialId: 'AA',
  rpId: 'example.com',
  userHandle: 'AA',
  userName: 'me',
  privateKey: 'AA==',
  spaceId: 'server-space',
  addedAt: 0,
);

/// A member who may have what the WebDAV space 'locked' holds, and nothing of a server space whose chain wasn't read.
const _hidden = HiddenPasswords({}, {'locked'});

SpaceExportRule _rule({Set<String> blocked = const {}}) =>
    SpaceExportRule(blocked: blocked, known: blocked, isServerSpace: (_) => false);

void main() {
  final vault = VaultState(
    phase: VaultPhase.unlocked,
    vault: const VaultInfo(id: 'test'),
    logins: const [_own, _inSpace],
    cards: const [_card],
    contacts: const [_contact],
  );

  test('counts the items of each kind the vault holds', () {
    final exportable = ExportableVault.of(vault, _rule());
    expect(QrItemKind.logins.countIn(exportable, _hidden, vault.contacts), 2);
    expect(QrItemKind.cards.countIn(exportable, _hidden, vault.contacts), 1);
    expect(QrItemKind.contacts.countIn(exportable, _hidden, vault.contacts), 1);
    expect(QrItemKind.passkeys.countIn(exportable, _hidden, vault.contacts), 0);
  });

  test('takes only the kinds that are switched on, and never a File item', () {
    final scoped = qrScoped(vault.copyWith(files: const [_file]), {QrItemKind.cards});

    expect(scoped.cards, [_card]);
    expect(scoped.logins, isEmpty);
    expect(scoped.contacts, isEmpty);
    expect(scoped.files, isEmpty);
  });

  test('leaves out the items of a space that forbids export', () {
    final scoped = qrScoped(vault, {...QrItemKind.values});
    final items = qrItemsOf(ExportableVault.of(scoped, _rule(blocked: {'locked'})), scoped.contacts, _hidden);

    expect(items.logins, [_own]);
    expect(items.cards, [_card]);
    expect(items.contacts, [_contact]);
    expect(items.count, 3);
  });

  test('carries every item of a vault with no rules, contacts included', () {
    final scoped = qrScoped(vault, {...QrItemKind.values});
    final items = qrItemsOf(ExportableVault.of(scoped, _rule()), scoped.contacts, _hidden);

    expect(items.count, 4);
  });

  test('leaves out a login whose password a space hides, and a passkey whose key it keeps', () {
    final withKey = vault.copyWith(passkeys: const [_passkey]);
    final scoped = qrScoped(withKey, {...QrItemKind.values});
    final exportable = ExportableVault.of(scoped, _rule());
    // No chain of 'locked' is known to this member, so its login hides, and the server space's passkey with it
    final items = qrItemsOf(exportable, scoped.contacts, const HiddenPasswords());

    expect(items.logins, [_own]);
    expect(items.passkeys, isEmpty);
    expect(QrItemKind.logins.countIn(exportable, const HiddenPasswords(), scoped.contacts), 1);
    expect(QrItemKind.passkeys.countIn(exportable, const HiddenPasswords(), scoped.contacts), 0);
    expect(QrItemKind.passkeys.countIn(exportable, const HiddenPasswords({}, {'server-space'}), scoped.contacts), 1);
  });
}

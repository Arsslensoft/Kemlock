import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/export/qr_items.dart';
import 'package:kemlock/features/export/space_export.dart';
import 'package:kemlock/models/contact.dart';
import 'package:kemlock/models/login.dart';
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
    expect(QrItemKind.logins.countIn(vault), 2);
    expect(QrItemKind.cards.countIn(vault), 1);
    expect(QrItemKind.contacts.countIn(vault), 1);
    expect(QrItemKind.passkeys.countIn(vault), 0);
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
    final items = qrItemsOf(ExportableVault.of(scoped, _rule(blocked: {'locked'})), scoped.contacts);

    expect(items.logins, [_own]);
    expect(items.cards, [_card]);
    expect(items.contacts, [_contact]);
    expect(items.count, 3);
  });

  test('carries every item of a vault with no rules, contacts included', () {
    final scoped = qrScoped(vault, {...QrItemKind.values});
    final items = qrItemsOf(ExportableVault.of(scoped, _rule()), scoped.contacts);

    expect(items.count, 4);
  });
}

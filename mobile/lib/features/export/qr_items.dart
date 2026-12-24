/// The vault items a QR transfer can carry beside the codes (docs in Klavidor-core, `docs/qr-transfer.md`), and what the
/// export sheet makes of the vault for them: the kinds the person ticked, less what a space's rules keep out of exports.
/// Attached files never travel, and neither do the accounts kept on a security key.
library;

import '../../models/contact.dart';
import '../../vault/qr_transfer.dart';
import '../../vault/vault_controller.dart';
import '../spaces/hidden_passwords.dart';
import 'space_export.dart';

/// A kind of item a QR transfer can carry.
enum QrItemKind {
  logins('export.chip.logins'),
  cards('export.chip.cards'),
  identities('export.chip.identities'),
  notes('export.chip.notes'),
  keys('export.chip.keys'),
  passkeys('export.chip.passkeys'),
  contacts('export.chip.contacts');

  const QrItemKind(this.chipId);

  /// The message that counts the items of the kind ("3 logins"), which is also what the switch says.
  final String chipId;

  /// How many items of this kind the codes could carry: those of [exportable] (less what a space's rules keep out) that [hidden]
  /// lets this member have (a login whose password a space hides, a passkey whose key it keeps), and the vault's [contacts].
  int countIn(ExportableVault exportable, HiddenPasswords hidden, List<Contact> contacts) => switch (this) {
    logins => hidden.withoutHidden(exportable.logins).length,
    cards => exportable.cards.length,
    identities => exportable.identities.length,
    notes => exportable.notes.length,
    keys => exportable.keys.length,
    passkeys => hidden.withoutHiddenKeys(exportable.passkeys).length,
    QrItemKind.contacts => contacts.length,
  };
}

/// [vault] with only the items of [kinds]: what the transfer is made from. A File item is never in it.
VaultState qrScoped(VaultState vault, Set<QrItemKind> kinds) => vault.copyWith(
  logins: kinds.contains(QrItemKind.logins) ? vault.logins : const [],
  cards: kinds.contains(QrItemKind.cards) ? vault.cards : const [],
  identities: kinds.contains(QrItemKind.identities) ? vault.identities : const [],
  notes: kinds.contains(QrItemKind.notes) ? vault.notes : const [],
  keys: kinds.contains(QrItemKind.keys) ? vault.keys : const [],
  passkeys: kinds.contains(QrItemKind.passkeys) ? vault.passkeys : const [],
  contacts: kinds.contains(QrItemKind.contacts) ? vault.contacts : const <Contact>[],
  files: const [],
);

/// The items of [exportable] and the [contacts] of the scoped vault (always its own, never in a space) as the transfer takes them:
/// a login whose password a space hides from this member stays out, and so does a passkey whose private key it keeps ([hidden]),
/// as in the file exports, since the codes would carry both.
QrItems qrItemsOf(ExportableVault exportable, List<Contact> contacts, HiddenPasswords hidden) => QrItems(
  logins: hidden.withoutHidden(exportable.logins),
  cards: exportable.cards,
  identities: exportable.identities,
  notes: exportable.notes,
  keys: exportable.keys,
  passkeys: hidden.withoutHiddenKeys(exportable.passkeys),
  contacts: contacts,
);

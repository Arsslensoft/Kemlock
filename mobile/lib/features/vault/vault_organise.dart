/// What the Vault tab filters and sorts by beyond what a row shows: each item's tags, its space and when it changed, read the
/// same way for every kind, and the comparison each sort order makes.
library;

import '../../models/vault_entry.dart';
import '../../vault/vault_controller.dart';
import '../accounts/service_names.dart' show fold;
import '../settings/prefs.dart' show VaultSort;
import 'vault_items.dart';

/// An item's tags, space and last change, as the vault stores them.
class VaultItemMeta {
  const VaultItemMeta({this.tags = const {}, this.spaceId, this.changedAt = 0});

  final Set<String> tags;

  /// The shared space the item is in; null for the vault's own.
  final String? spaceId;

  /// Epoch ms of its last change, or of when it was added.
  final int changedAt;
}

/// The meta of every item the Vault tab lists, by item id. A contact has no tags and is never in a space.
Map<String, VaultItemMeta> vaultItemMeta(VaultState state) {
  VaultItemMeta of(VaultEntry<Object?> entry, List<String>? tags) =>
      VaultItemMeta(tags: {...?tags}, spaceId: entry.spaceId, changedAt: entry.changedAt);
  return {
    for (final login in state.logins) login.id: of(login, login.tags),
    for (final card in state.cards) card.id: of(card, card.tags),
    for (final identity in state.identities) identity.id: of(identity, identity.tags),
    for (final key in state.keys) key.id: of(key, key.tags),
    for (final note in state.notes) note.id: of(note, note.tags),
    for (final file in state.files) file.id: of(file, file.tags),
    for (final passkey in state.passkeys) passkey.id: of(passkey, passkey.tags),
    for (final contact in state.contacts) contact.id: of(contact, null),
  };
}

/// Every tag of the items, sorted without regard to case or accents, each once.
List<String> vaultTags(Map<String, VaultItemMeta> meta) {
  final tags = {for (final item in meta.values) ...item.tags}.toList();
  tags.sort((a, b) => fold(a).compareTo(fold(b)));
  return tags;
}

/// The spaces that hold at least one item, by id, in the order they are first met.
List<String> vaultSpaces(Map<String, VaultItemMeta> meta) => {
  for (final item in meta.values)
    if (item.spaceId != null && item.spaceId!.isNotEmpty) item.spaceId!,
}.toList();

/// The comparison [sort] makes between two rows. Equal rows go by name, then by when they were added, so the order is stable.
int Function(VaultListItem a, VaultListItem b) vaultComparator(
  VaultSort sort, {
  Map<String, VaultItemMeta> meta = const {},
  Map<String, int> lastUsed = const {},
}) {
  int byName(VaultListItem a, VaultListItem b) {
    final name = a.sortName.compareTo(b.sortName);
    return name != 0 ? name : a.addedAt.compareTo(b.addedAt);
  }

  int newestFirst(int x, int y, VaultListItem a, VaultListItem b) {
    final order = y.compareTo(x);
    return order != 0 ? order : byName(a, b);
  }

  return switch (sort) {
    VaultSort.name => byName,
    VaultSort.nameDesc => (a, b) => byName(b, a),
    VaultSort.modified => (a, b) => newestFirst(meta[a.id]?.changedAt ?? a.addedAt, meta[b.id]?.changedAt ?? b.addedAt, a, b),
    VaultSort.added => (a, b) => newestFirst(a.addedAt, b.addedAt, a, b),
    VaultSort.lastUsed => (a, b) => newestFirst(lastUsed[a.id] ?? 0, lastUsed[b.id] ?? 0, a, b),
  };
}

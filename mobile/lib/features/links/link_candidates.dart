// What the "Link an item" picker offers for an item (the web vault's `linkCandidates`): the items of the vault, in the person's
// own vault and in the spaces they can write to, that are not the item itself and are not linked to it already, narrowed by what
// they typed. A link writes both items, so an item the person may not change is not offered, nor one with no item id yet. Pure Dart.

import 'package:kemlock_core/vault/item_links.dart';

import '../../crypto/account/encoding.dart' show Owner;
import '../../models/vault_entry.dart';
import '../accounts/service_names.dart' show fold;
import '../sync/sync_merge.dart' show Lists;
import 'link_view.dart';

/// The entries of [lists] that [entry] can be linked to, [query] being words that each must be in the entry's name or one of the
/// lines its kind is found by, ignoring case. Sorted by name, then kind. [canEdit] says whether the person may change an entry:
/// the picker offers none they may not. [account] is the vault's Klavidor Server account owner, for the item ids of the entries.
List<VaultEntry<Object?>> linkCandidates(
  Lists lists,
  VaultEntry<Object?> entry, {
  String query = '',
  bool Function(VaultEntry<Object?> candidate)? canEdit,
  Owner? account,
}) {
  // A link names the item id of both ends: an entry that has none yet (its id is not a UUID, and no Klavidor Server account can make
  // one) is linked to nothing, and nothing is linked to it
  bool hasItemId(VaultEntry<Object?> candidate) => isLinkId(linkIdOf(candidate, account: account));
  if (!hasItemId(entry)) {
    return const [];
  }
  final linked = linkedItemsOf(lists, entry, account: account);
  final taken = {
    for (final item in linked)
      if (item.entry case final other?) (other.runtimeType, other.id),
  };
  final words = fold(query).split(RegExp(r'\s+')).where((word) => word.isNotEmpty).toList();
  bool matches(VaultEntry<Object?> candidate) {
    if (words.isEmpty) {
      return true;
    }
    final text = entrySearchText(candidate).map(fold).toList();
    return words.every((word) => text.any((line) => line.contains(word)));
  }

  final found = [
    for (final candidate in entriesOf(lists))
      if (!(candidate.runtimeType == entry.runtimeType && candidate.id == entry.id) &&
          !taken.contains((candidate.runtimeType, candidate.id)) &&
          hasItemId(candidate) &&
          (canEdit?.call(candidate) ?? true) &&
          matches(candidate))
        candidate,
  ];
  found.sort((a, b) {
    final byName = fold(entryName(a)).compareTo(fold(entryName(b)));
    return byName != 0 ? byName : entryKindLabelId(a).compareTo(entryKindLabelId(b));
  });
  return found;
}

// An item that changes owner may need a new id: the server holds an id as its owner's and refuses it from any other
// (`needsNewIdToMove`). The ids given anew are kept here, for what is on screen or on record by an old one.
//
// An old id can be an entry again: the space that holds it brings its own copy in beside the renamed one, or an item taken
// home from a space is listed there again. Those are two items, so an old id is followed only while no entry has it.

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/vault/item_links.dart' show entriesOf;

import '../models/vault_entry.dart';
import 'vault_controller.dart';

export 'package:kemlock_core/vault/item_links.dart' show needsNewIdToMove, renamesMade, withNewIds;

/// The ids items were given anew while the app runs, by the old ones.
final newIdsProvider = NotifierProvider<NewIds, Map<String, String>>(NewIds.new);

class NewIds extends Notifier<Map<String, String>> {
  @override
  Map<String, String> build() => const {};

  void add(Map<String, String> renamed) {
    final given = renamed.values.toSet();
    state = {
      // A name an item is given again no longer leads anywhere else
      for (final MapEntry(:key, :value) in state.entries)
        if (!given.contains(key)) key: value,
      ...renamed,
    };
  }

  /// The id the item asked for as [id] goes by now.
  String current(String id) => state.containsKey(id) ? heldIdIn(state, id, _entry) : id;

  /// [current] for a [copy] of an item, as a sheet or a form took it: an entry of another space under the copy's id is not
  /// it, while the one the copy was renamed to is in its space.
  String currentOf(VaultEntry<Object?> copy) => state.containsKey(copy.id) ? heldIdIn(state, copy.id, _entry, copy: copy) : copy.id;

  VaultState? _read;
  var _byId = const <String, VaultEntry<Object?>>{};

  /// The vault's entry under [id], if it holds one: found once per state of the vault, as a list asks for each row.
  VaultEntry<Object?>? _entry(String id) {
    final vault = ref.read(vaultControllerProvider);
    if (!identical(vault, _read)) {
      _read = vault;
      _byId = {for (final entry in entriesOf(vault.lists)) entry.id: entry};
    }
    return _byId[id];
  }
}

/// [id] followed through [renamed] to the last name it was given, whatever the vault holds: what was recorded by an old id is
/// read with [heldIdIn].
String currentIdIn(Map<String, String> renamed, String id) {
  var now = id;
  // Never more steps than there are names, so a circle ends too
  for (var step = 0; step < renamed.length; step++) {
    final next = renamed[now];
    if (next == null) break;
    now = next;
  }
  return now;
}

/// The id the item asked for as [id] goes by, where [entryOf] gives the vault's entry under an id: [id] itself while an entry has it, else the one [renamed]
/// leads to. With [copy], the entry under [id] is passed over when it is of another space than the copy and the renamed one
/// is of the copy's: the copy was taken before the rename, and [id] has become another item since.
String heldIdIn(Map<String, String> renamed, String id, VaultEntry<Object?>? Function(String id) entryOf, {VaultEntry<Object?>? copy}) {
  if (!renamed.containsKey(id)) return id;
  final next = currentIdIn(renamed, id);
  final here = entryOf(id);
  if (here == null) return next;
  final there = copy == null ? null : entryOf(next);
  String space(VaultEntry<Object?> entry) => entry.spaceId ?? '';
  return copy != null && there != null && space(here) != space(copy) && space(there) == space(copy) ? next : id;
}

/// The id the item shown as [id] goes by now, for a widget's build, which is run again when the item is given a new one.
String followedId(WidgetRef ref, String id) {
  final renamed = ref.watch(newIdsProvider);
  if (!renamed.containsKey(id)) return id;
  return ref.watch(
    vaultControllerProvider.select((vault) {
      final lists = vault.lists;
      return heldIdIn(renamed, id, (wanted) => entriesOf(lists).firstWhereOrNull((entry) => entry.id == wanted));
    }),
  );
}

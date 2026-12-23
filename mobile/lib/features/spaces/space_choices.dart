// The server spaces and collections an item may be put in from this phone, and the collection picked for it.
//
// What may be written comes from the chains the runs verified (`hiddenPasswordsProvider`); the names are read from the
// server while a picker shows. A space puts an item it has no collection for in its first one, which more members may
// read, so the collection picked is recorded in the space's scope state once the item is in the space.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_entry.dart';
import '../../vault/item_links.dart' show entriesOf;
import '../../vault/vault_controller.dart';
import '../sync/sync_merge.dart' show Lists;
import 'hidden_passwords.dart';
import 'km_server_spaces.dart' show KmServerSpaces;
import 'server_spaces_list.dart' show serverSpacesSourceProvider;

/// A collection of a server space this account may write in.
typedef WritableCollection = ({String space, String collection, bool alone});

/// The collections this account may write in, by the verified chains: none of a space whose keys wait to be replaced.
List<WritableCollection> writableCollections(HiddenPasswords hidden) {
  final found = <WritableCollection>[];
  for (final MapEntry(key: space, value: hold) in hidden.spaces.entries) {
    final chain = hold.chain;
    if (chain.spaceKeyMarked) continue;
    for (final collection in chain.collections.keys) {
      if (chain.markedCollections.contains(collection)) continue;
      if (chain.accessOf(hold.account, collection)?.edit ?? false) {
        found.add((space: space, collection: collection, alone: chain.collections.length == 1));
      }
    }
  }
  return found;
}

/// The names of the server spaces and their collections, by id. One that can't be read is left out.
typedef SpaceNamesRead = ({Map<String, String> spaces, Map<String, String> collections});

final serverSpaceNamesProvider = FutureProvider.autoDispose<SpaceNamesRead>((ref) async {
  final spaces = <String, String>{};
  final collections = <String, String>{};
  final source = ref.watch(serverSpacesSourceProvider);
  final held = ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces.keys.join(' ')));
  if (source == null || held.isEmpty) return (spaces: spaces, collections: collections);
  try {
    for (final entry in await source.load()) {
      spaces[entry.id] = entry.name;
    }
    if (source is KmServerSpaces && ref.mounted) {
      for (final MapEntry(:key, :value) in ref.read(hiddenPasswordsProvider).spaces.entries) {
        collections.addAll(await source.collectionNames(key, value.chain));
      }
    }
  } catch (_) {
    // The ids' starts stand in for what wasn't read
  }
  return (spaces: spaces, collections: collections);
});

/// The space and collection picked last.
final pickedCollectionProvider = NotifierProvider<PickedCollection, SpacePlace?>(PickedCollection.new);

class PickedCollection extends Notifier<SpacePlace?> {
  @override
  SpacePlace? build() {
    ref.watch(vaultControllerProvider.select((state) => state.session));
    return null;
  }

  void pick(String space, String collection) => _set((
    space: space,
    collection: collection,
    before: {
      for (final VaultEntry<Object?> entry in entriesOf(ref.read(vaultControllerProvider).lists))
        if (entry.spaceId == space) entry.id,
    },
  ));

  void clear() => _set(null);

  /// Told to the rights the vault checks too: an item being put there may be written by the collection picked for it.
  void _set(SpacePlace? place) {
    state = place;
    ref.read(hiddenPasswordsProvider.notifier).pick(place);
  }

  /// The items put in the picked space since it was picked, each with the collection; null when there is none yet. The
  /// pick is used once.
  ({String space, Map<String, String> ids})? take(Lists lists) {
    final pick = state;
    if (pick == null) return null;
    final ids = {
      for (final entry in entriesOf(lists))
        if (entry.spaceId == pick.space && !pick.before.contains(entry.id)) entry.id: pick.collection,
    };
    if (ids.isEmpty) return null;
    // Kept with the space's items before the pick is let go, so the rights stay checked against it
    ref.read(hiddenPasswordsProvider.notifier).place(pick.space, ids);
    _set(null);
    return (space: pick.space, ids: ids);
  }
}

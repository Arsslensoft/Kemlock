// The server spaces and collections an item may be put in from this phone, and the collection picked for it.
//
// What may be written comes from the chains the runs verified (`hiddenPasswordsProvider`); the names are read from the
// server while a picker shows. A space puts an item it has no collection for in its first one, which more members may
// read, so the collection picked is recorded in the space's scope state once the item is in the space.

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/vault_entry.dart';
import '../../vault/item_links.dart' show entriesOf;
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../sync/kemlock/km_cache.dart' show KmCache;
import '../sync/sync_merge.dart' show Lists;
import '../sync/sync_store.dart';
import 'hidden_passwords.dart';
import 'km_server_spaces.dart' show KmServerSpaces, kmSpaceCacheKey;
import 'server_spaces_list.dart' show serverSpacesSourceProvider;
import 'space_scope.dart' show serverSpaceUuidOrNull, spaceCollectionsOf;
import 'space_state.dart';

/// A collection of a server space this account may write in.
typedef WritableCollection = ({String space, String collection, bool alone});

/// The collections this account may write in, by the verified chains: none of a space whose keys wait to be replaced.
List<WritableCollection> writableCollections(Map<String, SpaceHold> holds) {
  final found = <WritableCollection>[];
  for (final MapEntry(key: space, value: hold) in holds.entries) {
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

/// The chains as the last runs verified and stored them, with where each entry is, by the space's id on the server: what
/// the picker offers right after unlock, before a run reports them. It opens nothing: hidden passwords stay hidden until
/// a run.
final storedSpaceHoldsProvider = FutureProvider.autoDispose<Map<String, SpaceHold>>((ref) async {
  final session = ref.watch(vaultControllerProvider.select((state) => state.session));
  final account = ref.watch(syncProvider.select((sync) => sync.settings?.kemlock?.accountId));
  final listed = ref.watch(syncProvider.select((sync) => sync.listedSpaces));
  final holds = <String, SpaceHold>{};
  if (session == null || account == null || listed == null) return holds;
  final spaces = ref.read(syncProvider).settings?.spaces ?? const [];
  final store = ref.read(vaultStoreProvider);
  final states = await ref.read(syncProvider.notifier).loadScopeStates(session);
  for (final space in listed) {
    try {
      final cache = KmCache.fromJson(await store.loadEncryptedValue(kmSpaceCacheKey(space), session));
      final chain = SpaceState.tryFromJson(cache.extra['chainState']);
      if (chain == null || !(chain.member(account)?.isConfirmed ?? false)) continue;
      final here = spaces.firstWhereOrNull((other) => serverSpaceUuidOrNull(other.id) == space)?.id ?? space;
      holds[space] = SpaceHold(chain: chain, account: account, collections: spaceCollectionsOf(states[here]?.extra ?? const {}));
    } catch (_) {
      // A cache that doesn't open offers nothing
    }
  }
  return holds;
});

/// Whether there is a space an item could be put in: a WebDAV space, or a collection of a server space this account may
/// write in.
final hasSpacesToPickProvider = Provider.autoDispose<bool>((ref) {
  if (ref.watch(syncProvider.select((sync) => sync.settings?.spaces.isNotEmpty ?? false))) return true;
  final holds = {
    ...?ref.watch(storedSpaceHoldsProvider).value,
    ...ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces)),
  };
  return writableCollections(holds).isNotEmpty;
});

/// The names of the server spaces and their collections, by id. One that can't be read is left out.
typedef SpaceNamesRead = ({Map<String, String> spaces, Map<String, String> collections});

final serverSpaceNamesProvider = FutureProvider.autoDispose<SpaceNamesRead>((ref) async {
  final spaces = <String, String>{};
  final collections = <String, String>{};
  final source = ref.watch(serverSpacesSourceProvider);
  final reported = ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces.keys.join(' ')));
  final stored = ref.watch(storedSpaceHoldsProvider).value ?? const <String, SpaceHold>{};
  if (source == null || (reported.isEmpty && stored.isEmpty)) return (spaces: spaces, collections: collections);
  try {
    for (final entry in await source.load()) {
      spaces[entry.id] = entry.name;
    }
    if (source is KmServerSpaces && ref.mounted) {
      for (final MapEntry(:key, :value) in {...stored, ...ref.read(hiddenPasswordsProvider).spaces}.entries) {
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

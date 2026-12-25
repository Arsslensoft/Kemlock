// The server spaces and collections an item may be put in from this phone, and the collection picked for it.
//
// What may be written comes from the chains the runs verified (`hiddenPasswordsProvider`); the names are read from the
// server while a picker shows, and the last ones read are kept in the vault for when it can't answer
// (`kept_space_names.dart`). A space puts an item it has no collection for in its first one, which more members may
// read, so the form holds the collection picked ([CollectionPick]) and passes it with the save of its one item, and the
// vault records it before the item is in the space. Nothing waits for an item to turn up.

import 'dart:async';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../sync/kemlock/km_cache.dart' show KmCache;
import '../sync/sync_store.dart';
import 'hidden_passwords.dart';
import 'kept_space_names.dart';
import 'km_server_spaces.dart' show KmServerSpaces, kmSpaceCacheKey;
import 'server_spaces_list.dart' show ServerSpaceEntry, serverSpacesSourceProvider;
import 'space_overview.dart' show shortId;
import 'space_policies_provider.dart' show spacePoliciesProvider;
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
  final holds = {...?ref.watch(storedSpaceHoldsProvider).value, ...ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces))};
  return writableCollections(holds).isNotEmpty;
});

/// The names of the server spaces and their collections, by id. One never read is left out, or stands as the start of its
/// id for a space the server just listed.
typedef SpaceNamesRead = ({Map<String, String> spaces, Map<String, String> collections});

/// How long after a read that failed the server is asked again, while the names still show; twice as long after each more that
/// failed, up to [spaceNamesRetryMost].
const spaceNamesRetry = Duration(seconds: 15);
const spaceNamesRetryMost = Duration(minutes: 5);

/// The reads that failed in a row while something shows the names.
class _FailedReads {
  int count = 0;

  Duration get pause {
    final next = spaceNamesRetry * (1 << count.clamp(0, 10));
    return next < spaceNamesRetryMost ? next : spaceNamesRetryMost;
  }
}

/// When a sync last went through, of the vault's own entries or a space.
int _lastSync(SyncSnapshot sync) => sync.status.values.fold(0, (last, scope) => max(last, scope.lastSyncAt ?? 0));

final _failedReadsProvider = Provider.autoDispose<_FailedReads>((ref) => _FailedReads());

/// What one read of the server gave, and the vault it was read for.
typedef _ServerAnswer = ({String vault, List<ServerSpaceEntry> entries, Map<String, String> collections});

/// Asks the server for the names while something shows them, and keeps what it answered in the vault.
final _serverAnswerProvider = FutureProvider.autoDispose<_ServerAnswer>((ref) async {
  final source = ref.watch(serverSpacesSourceProvider);
  final failedReads = ref.watch(_failedReadsProvider);
  final reported = ref.watch(hiddenPasswordsProvider.select((hidden) => hidden.spaces.keys.join(' ')));
  // A space compared since, here or on another device, has names to open now
  ref.watch(spacePoliciesProvider.select((policies) => (policies.known.toList()..sort()).join(' ')));
  final stored = ref.watch(storedSpaceHoldsProvider.future);
  final (vault, session) = ref.watch(vaultControllerProvider.select((state) => (state.vault.id, state.session)));
  var entries = const <ServerSpaceEntry>[];
  final collections = <String, String>{};
  _ServerAnswer answer() => (vault: vault, entries: entries, collections: collections);
  if (source == null) return answer();
  // Taken before the first wait: what was read is kept also when the picker closed meanwhile
  final sync = ref.read(syncProvider.notifier);
  final account = sync.snapshot.settings?.kemlock?.accountId;
  // Waited for, so the server isn't asked once before they are read and again after, which it may refuse
  var offered = const <String, SpaceHold>{};
  try {
    offered = await stored;
  } catch (_) {
    // What the runs reported still names its spaces
  }
  if (!ref.mounted || (reported.isEmpty && offered.isEmpty)) return answer();
  var failed = false;
  try {
    entries = await source.load();
    final listed = {for (final entry in entries) entry.id};
    // Kept before the collections are read, which may fail on their own
    if (session != null) await sync.keepSpaceNames(session, account: account, listed: listed, spaces: openedNames(entries));
    if (ref.mounted) {
      final holds = {...offered, ...ref.read(hiddenPasswordsProvider).spaces};
      // A listed space whose name didn't open and was never read would show as an id: worth asking again, unless it waits
      // for the person to compare its fingerprint, which no read brings about
      final kept = sync.snapshot.spaceNames.spaces;
      failed = entries.any(
        (entry) =>
            entry.status != 'compare' && holds.containsKey(entry.id) && entry.name == shortId(entry.id) && !kept.containsKey(entry.id),
      );
      if (source is KmServerSpaces) {
        for (final MapEntry(:key, :value) in holds.entries) {
          if (!listed.contains(key)) continue;
          try {
            final names = (await source.openNames(key, value.chain)).collections;
            collections.addAll(names);
            if (session != null) await sync.keepSpaceNames(session, account: account, collections: {key: names});
          } catch (_) {
            // One space that can't be read hides no other's names
            failed = true;
          }
        }
      }
    }
  } catch (_) {
    failed = true;
  }
  // Cancelled with the provider, so nothing is asked once no picker shows
  if (!failed) {
    failedReads.count = 0;
  } else if (ref.mounted) {
    final again = Timer(failedReads.pause, ref.invalidateSelf);
    failedReads.count++;
    ref.onDispose(again.cancel);
    // A sync that went through says the server answers again: nobody waits out a long pause then
    ref.listen(syncProvider.select(_lastSync), (before, after) {
      if (after <= before!) return;
      failedReads.count = 0;
      ref.invalidateSelf();
    });
  }
  return answer();
});

/// The names a screen shows: what the server answered while it shows, over what was last read and kept in the vault, which
/// stands while the server hasn't answered or can't be asked.
final serverSpaceNamesProvider = Provider.autoDispose<SpaceNamesRead>((ref) {
  final kept = ref.watch(syncProvider.select((sync) => sync.spaceNames));
  final vault = ref.watch(vaultControllerProvider.select((state) => state.vault.id));
  // Held here too, so the count outlives each read
  ref.watch(_failedReadsProvider);
  final last = ref.watch(_serverAnswerProvider).value;
  // While the next read runs the last answer is still held, which may be another vault's
  final read = last?.vault == vault ? last : null;
  final entries = read?.entries ?? const <ServerSpaceEntry>[];
  return (
    spaces: {
      // The start of an id, for a name that didn't open, stands only where none was read before
      for (final entry in entries) entry.id: entry.name,
      ...kept.spaces,
      ...openedNames(entries),
    },
    collections: {for (final names in kept.collections.values) ...names, ...?read?.collections},
  );
});

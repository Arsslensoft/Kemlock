/// Sync settings and status for the open vault, ported from `syncStore.ts`,
/// shared by the scheduler (which runs syncs, see `sync_scheduler.dart`) and
/// the dialogs (which show and change them). The settings hold the WebDAV
/// password and the sync keys, so they're stored encrypted with the vault.
///
/// Watch [syncProvider] for the [SyncSnapshot]; call its notifier to load,
/// change or forget settings, and to ask for a sync:
///
/// ```dart
/// final sync = ref.watch(syncProvider);
/// final store = ref.read(syncProvider.notifier);
/// await store.saveSettings(sync.settings!.copyWith(personal: null), session);
/// await store.forgetScope(personalScope, session);
/// ```
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../core/providers.dart';
import '../../crypto/account/encoding.dart' show uuidBytes;
import '../../platform/device_keys.dart';
import '../../platform/network.dart';
import '../../platform/pinned_http.dart';
import '../../vault/lock_safe_vault_store.dart' show SessionWipedError;
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_store.dart';
import '../spaces/kept_space_names.dart';
import '../spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import '../spaces/space_scope.dart'
    show serverSpaceUuidOrNull, spaceCollectionsOf, spaceExtraWithNewIds, spaceSeenCollectionsOf, withSpaceCollections;
import 'kemlock/km_cache.dart' show KmCache, KmCacheStore;
import 'kemlock/km_failover.dart' show KmAway;
import 'kemlock/km_files.dart' show kmUnsentFilesKey, kmUnsentFilesOf;
import 'kemlock/km_host.dart' show KmHost;
import 'kemlock/km_models.dart';
import 'kemlock_host_factory.dart';
import 'kemlock_resume.dart' show needsSignIn;
import 'removal_guard.dart';
import 'sync.dart';
import 'vaultwarden/vw_api.dart' show VwClientInfo;
import 'webdav.dart';

/// How long sync waits after the last change before syncing it, in ms.
const settleMs = 2000;

const _keySettings = 'backmycodes_sync';
const _keyState = 'backmycodes_sync_state';
const _keyListed = 'backmycodes_sync_spaces';

/// Sync turned off: no vault sync and no spaces.
const noSync = SyncSettings();

/// How one scope's last sync went.
@immutable
class ScopeStatus {
  const ScopeStatus({this.lastSyncAt, this.problem, this.count = 0, this.unsent = 0, this.formerSigner = false});

  /// Epoch ms of the last sync that went through, or null.
  final int? lastSyncAt;

  /// Why the last try failed, or null when it went through.
  final SyncProblem? problem;

  /// With [SyncProblem.removals], how many entries would go;
  /// after a sync that went through, how many items were left alone because
  /// they can't be read.
  final int count;

  /// How many attached files the server refused at the last run that went through; they stay on this phone.
  final int unsent;

  /// With [SyncProblem.kemlockOlder] of a server space: its list of items is signed by someone who can no longer edit,
  /// and only a member who can, syncing a change, gets it going again. Taking the server's copy wouldn't.
  final bool formerSigner;

  /// The same, of a scope found to need no sync at [time].
  ScopeStatus at(int time) => ScopeStatus(lastSyncAt: time, problem: problem, count: count, unsent: unsent, formerSigner: formerSigner);

  @override
  bool operator ==(Object other) =>
      other is ScopeStatus &&
      other.lastSyncAt == lastSyncAt &&
      other.problem == problem &&
      other.count == count &&
      other.unsent == unsent &&
      other.formerSigner == formerSigner;

  @override
  int get hashCode => Object.hash(lastSyncAt, problem, count, unsent, formerSigner);

  @override
  String toString() => 'ScopeStatus($lastSyncAt, ${problem?.name}${count != 0 ? ', $count' : ''})';
}

/// Sync as the screens see it.
@immutable
class SyncSnapshot {
  const SyncSnapshot({
    this.settings,
    this.status = const {},
    this.running = false,
    this.leftSpaces = const {},
    this.unchangedSpaces = const {},
    this.listedSpaces,
    this.spaceNames = const KeptSpaceNames(),
  });

  /// null while the vault is locked or the settings are loading.
  final SyncSettings? settings;

  /// By scope: [personalScope] or a space id.
  final Map<String, ScopeStatus> status;

  /// True while a sync runs.
  final bool running;

  /// The server spaces this phone still holds items of though the server no longer lists the account in them.
  final Set<String> leftSpaces;

  /// The server spaces the last run didn't read, because nothing in them had changed.
  final Set<String> unchangedSpaces;

  /// The server spaces the account was in when the server last listed them, kept with the settings; null until it has once.
  final Set<String>? listedSpaces;

  /// The names of the server spaces and their collections as last read, for when the server can't be asked. They are the
  /// vault's secrets: never logged.
  final KeptSpaceNames spaceNames;

  SyncSnapshot _with({
    Object? settings = _same,
    Map<String, ScopeStatus>? status,
    bool? running,
    Set<String>? leftSpaces,
    Set<String>? unchangedSpaces,
    Set<String>? listedSpaces,
    KeptSpaceNames? spaceNames,
  }) => SyncSnapshot(
    settings: identical(settings, _same) ? this.settings : settings as SyncSettings?,
    status: status ?? this.status,
    running: running ?? this.running,
    leftSpaces: leftSpaces ?? this.leftSpaces,
    unchangedSpaces: unchangedSpaces ?? this.unchangedSpaces,
    listedSpaces: listedSpaces ?? this.listedSpaces,
    spaceNames: spaceNames ?? this.spaceNames,
  );

  @override
  String toString() => 'SyncSnapshot($settings, $status, running: $running)';
}

const _same = Object();

/// The name of the space with [spaceId] in [settings], or null for the
/// vault's own entries and for a space this vault isn't in.
String? spaceName(SyncSettings? settings, String? spaceId) {
  if (spaceId == null || spaceId.isEmpty) return null;
  for (final space in settings?.spaces ?? const <Space>[]) {
    if (space.id == spaceId) return space.name;
  }
  return null;
}

/// The certificates trusted on this phone, by server.
// Made once, before anything can trust a certificate: what a setup left behind goes then
final certificatePinsProvider = Provider<CertificatePins>((ref) => CertificatePins(ref.watch(keyValueStoreProvider))..sweep());

/// Talks to WebDAV folders, through a gated client, which makes no request while offline
/// mode is on. A server whose certificate the person trusted is reached with that one. Tests override it with a fake
/// server's client.
final webDavProvider = Provider<WebDav>((ref) {
  final plain = ref.watch(plainClientProvider);
  final pinned = ref.watch(plainPinnedClientFactoryProvider);
  final pins = ref.watch(certificatePinsProvider);
  final client = GatedClient(() => OriginPinnedClient(pins, (pin) => pin == null ? plain() : pinned(pin)), ref.watch(networkGateProvider));
  ref.onDispose(client.close);
  return WebDav(client);
});

/// Makes the plain client the servers' factory wraps, pinning a self-signed
/// certificate's fingerprint when given one. Tests override it to see what the gate lets
/// through.
final plainPinnedClientFactoryProvider = Provider<http.Client Function(String? pin)>(
  (ref) =>
      (pin) => pinnedHttpClient(pin: pin),
);

/// Makes the client the servers are talked to through: a gated one, which makes no request
/// while offline mode is on. Tests override it with a fake server's client.
final pinnedClientFactoryProvider = Provider<http.Client Function(String? pin)>((ref) {
  final make = ref.watch(plainPinnedClientFactoryProvider);
  final pins = ref.watch(certificatePinsProvider);
  return gatedClientFactory(ref.watch(networkGateProvider), (pin) => OriginPinnedClient(pins, make, fallback: pin));
});

/// Who this phone says it is to the old Vaultwarden server of a move: device type 1 on iOS and 0 on Android. The names and
/// the version are `VwClientInfo`'s own.
final vwClientInfoProvider = Provider<VwClientInfo>((ref) => VwClientInfo(deviceType: Platform.isIOS ? 1 : 0));

/// Makes the client Klavidor Server sync talks through: the gated, certificate-pinning factory, so nothing is sent
/// while offline mode is on and a server whose certificate the system doesn't trust is trusted only for the one the
/// person compared. `KmApi` makes no client of its own.
final kemlockClientFactoryProvider = Provider<http.Client Function(String? pin)>((ref) => ref.watch(pinnedClientFactoryProvider));

/// Signs this phone out of Klavidor Server when sync is turned off: opens the session and asks the server to
/// end this device's session. A server that can't be reached throws, and "Turn off" then only forgets the session
/// here. Tests override it.
final kemlockSignOutProvider = Provider<Future<void> Function(KemlockTarget target)>(
  (ref) => (target) async {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return;
    // The host that syncs, when there is one: a second would renew the same token beside it, which a server takes for
    // a stolen session
    final held = ref.read(kemlockHostProvider);
    final host =
        held ??
        makeKmHost(
          vault: ref.read(vaultStoreProvider),
          session: session,
          clientFor: ref.read(kemlockClientFactoryProvider),
          deviceKeys: ref.read(deviceKeysProvider),
        );
    try {
      await host.signOut(target);
    } finally {
      // One made for this alone
      if (held == null) kmRetire(host);
    }
  },
);

/// The open vault's sync settings and status.
final syncProvider = NotifierProvider<SyncNotifier, SyncSnapshot>(SyncNotifier.new);

/// The name of the space an entry belongs to, or null for the vault's own
/// (`useSpaceName`).
final spaceNameProvider = Provider.autoDispose.family<String?, String?>(
  (ref, spaceId) => spaceName(ref.watch(syncProvider.select((sync) => sync.settings)), spaceId),
);

/// Loads, keeps and changes the open vault's sync settings, and passes on
/// requests to sync.
class SyncNotifier extends Notifier<SyncSnapshot> {
  final _requests = <void Function({bool changed})>{};
  RemovalChoice? _removalChoice;
  final _restartFiles = <String>{};

  // Counts loads and unloads, so a load that finishes after the vault locked
  // or another load started doesn't bring back what it read.
  var _generation = 0;

  @override
  SyncSnapshot build() => const SyncSnapshot();

  /// The current snapshot, for code outside the widget tree.
  SyncSnapshot get snapshot => ref.mounted ? state : const SyncSnapshot();

  // Reads and writes the active vault, as the encrypted values in crypto.ts do.
  VaultStore get _vault => ref.read(vaultStoreProvider);

  void _update(SyncSnapshot next) {
    if (ref.mounted) state = next;
  }

  /// The last read or write of the scope states asked for, while one is under way: each waits for the one before, so none
  /// writes over what another wrote since it read them. Held for the storage's own time only, never across the network.
  Future<void>? _stateTurn;

  Future<T> _inTurn<T>(Future<T> Function() run) {
    // With none under way it starts at once: a future kept from before would carry the zone it was made in
    final done = _stateTurn?.then((_) => run()) ?? run();
    final turn = done.then<void>((_) {}, onError: (Object _) {});
    _stateTurn = turn;
    unawaited(
      turn.whenComplete(() {
        if (identical(_stateTurn, turn)) _stateTurn = null;
      }),
    );
    return done;
  }

  /// What each scope held after its last sync on this device.
  Future<Map<String, ScopeState>> loadScopeStates(VaultSession session) => _inTurn(() => _readScopeStates(session));

  Future<void> saveScopeStates(Map<String, ScopeState> states, VaultSession session) => _inTurn(() => _writeScopeStates(states, session));

  /// Writes what [change] makes of the stored states, with no other write between the read and this one; nothing when it
  /// answers null.
  Future<void> changeScopeStates(Map<String, ScopeState>? Function(Map<String, ScopeState> states) change, VaultSession session) =>
      _inTurn(() async {
        final next = change(await _readScopeStates(session));
        if (next != null) await _writeScopeStates(next, session);
      });

  /// Saves [ran], the states of the scopes a run went through, over what is stored now: the other scopes stay as they were
  /// written while it went, and one forgotten meanwhile ([forgottenScopes]) stays gone. With what else happened: scopes
  /// started over ([restartedScopes]), items put in a space ([placedIds]) and ids given anew ([renamedIds]). Answers with
  /// what is stored then.
  Future<Map<String, ScopeState>> saveRunStates(Map<String, ScopeState> ran, VaultSession session) => _inTurn(() async {
    final states = {
      ...await _readScopeStates(session),
      for (final MapEntry(:key, :value) in ran.entries)
        if (!forgottenScopes.contains(key)) key: value,
      ...restartedScopes,
    };
    final placed = [
      for (final MapEntry(:key, :value) in placedIds.entries) (space: key, ids: [...value.keys]),
    ];
    final next = {for (final MapEntry(:key, :value) in withPlaced(states).entries) key: withNewIdsIn(value, renamedIds)};
    await _writeScopeStates(next, session);
    for (final (:space, :ids) in placed) {
      for (final id in ids) {
        placedIds[space]?.remove(id);
      }
    }
    return next;
  });

  Future<Map<String, ScopeState>> _readScopeStates(VaultSession session) async {
    final stored = await _vault.loadEncryptedValue(_keyState, session);
    if (stored is! Map<String, Object?>) return {};
    return {
      for (final MapEntry(:key, :value) in stored.entries)
        if (value is Map<String, Object?>) key: ScopeState.fromJson(value),
    };
  }

  Future<void> _writeScopeStates(Map<String, ScopeState> states, VaultSession session) =>
      _vault.saveEncryptedValue(_keyState, {for (final MapEntry(:key, :value) in states.entries) key: value.toJson()}, session);

  /// Tells the trusted certificates which servers the open vault's [settings] use, so that one no vault needs goes.
  void _keepCertificates(SyncSettings settings) {
    final vaults = ref.read(vaultRegistryProvider);
    final servers = [
      ?settings.personal?.dav.url,
      for (final space in settings.spaces) space.target.dav.url,
      ?settings.vaultwarden?.server,
      for (final server in settings.kemlock?.servers ?? const <KemlockServer>[]) server.url,
    ];
    ref.read(certificatePinsProvider).keep(vaults.active, servers.map(Uri.tryParse).nonNulls, vaults: vaults.allVaultIds());
  }

  /// Trusts [fingerprint] for [server], on the person's own tap. Where a saved connection of the open vault uses that
  /// server, the certificate is recorded as the vault's at once: one that no vault uses goes at the next start, as one
  /// trusted in a setup that was then left does.
  void trustCertificate(Uri server, String fingerprint) {
    ref.read(certificatePinsProvider).trust(server, fingerprint);
    // Null while no vault is open
    if (state.settings case final settings?) _keepCertificates(settings);
  }

  /// Reads the open vault's sync settings; called when it unlocks. Throws
  /// when they can't be read, after which the caller unloads.
  Future<void> load(VaultSession session) async {
    final generation = ++_generation;
    final settings = await _vault.loadEncryptedValue(_keySettings, session);
    final states = await loadScopeStates(session);
    // A list that won't open leaves it unknown, which keeps every item of a space as it is
    final listed = await _vault.loadEncryptedValue(_keyListed, session).catchError((Object _) => null);
    // Names that won't open are read from the server again
    final names = await _vault.loadEncryptedValue(keySpaceNames, session).catchError((Object _) => null);
    if (generation != _generation) return;
    final held = settings == null ? noSync : SyncSettings.fromJson(settings);
    _keepCertificates(held);
    _update(
      SyncSnapshot(
        settings: held,
        listedSpaces: listed is List<Object?> ? {...listed.whereType<String>()} : null,
        spaceNames: KeptSpaceNames.fromJson(names),
        status: {
          for (final MapEntry(:key, :value) in states.entries)
            key: ScopeStatus(lastSyncAt: value.lastSyncAt, unsent: kmUnsentFilesOf(value.extra).length),
        },
      ),
    );
  }

  /// Forgets everything when the vault locks.
  void unload() {
    _generation++;
    _removalChoice = null;
    _restartFiles.clear();
    _moving.clear();
    // What was recorded for this vault is saved with its states, and is no other vault's
    placedIds.clear();
    renamedIds.clear();
    _update(const SyncSnapshot());
  }

  /// Stores new settings, then asks for a sync with them.
  Future<void> saveSettings(SyncSettings next, VaultSession session) async {
    final account = snapshot.settings?.kemlock?.accountId;
    await _vault.saveEncryptedValue(_keySettings, next.toJson(), session);
    if (!ref.mounted) return;
    _keepCertificates(next);
    _update(state._with(settings: next));
    // Signed out, or in as another account: the names kept are of the spaces of the one before
    if (account != null && account != next.kemlock?.accountId && !session.wiped) {
      _vault.removeEncryptedValue(keySpaceNames);
      _update(state._with(spaceNames: const KeptSpaceNames()));
    }
    requestSync();
  }

  /// Keeps the server spaces the server just listed the account in: what later tells a space that is gone from one that has
  /// said nothing yet (`HiddenPasswords.spaceGone`), offline too.
  Future<void> keepListedSpaces(Iterable<String> spaces, VaultSession session) async {
    final next = {...spaces};
    // The name of a space the account left doesn't stay behind, whether or not a picker is opened again
    await keepSpaceNames(session, account: snapshot.settings?.kemlock?.accountId, listed: next);
    if (setEquals(snapshot.listedSpaces, next)) return;
    await _vault.saveEncryptedValue(_keyListed, [...next], session);
    if (ref.mounted) _update(state._with(listedSpaces: next));
  }

  /// Keeps the names of server spaces and collections just read by [account] ([KeptSpaceNames.after]). Nothing is taken
  /// once the vault of [session] locked, or once another account is signed in than the one that read them. [state] has the
  /// names before this waits for anything. A save that fails is left: they are labels, which the next read brings again.
  Future<void> keepSpaceNames(
    VaultSession session, {
    required String? account,
    Set<String>? listed,
    Map<String, String> spaces = const {},
    Map<String, Map<String, String>> collections = const {},
  }) async {
    if (!ref.mounted || session.wiped) return;
    // Nothing is known of what is stored until the settings loaded, which a write would replace
    final settings = state.settings;
    if (settings == null || settings.kemlock?.accountId != account) return;
    final next = state.spaceNames.after(listed: listed, spaces: spaces, collections: collections);
    if (next == state.spaceNames) return;
    _update(state._with(spaceNames: next));
    try {
      await _vault.saveEncryptedValue(keySpaceNames, next.toJson(), session);
    } catch (_) {
      // Held until the vault locks
    }
  }

  /// Drops the remembered state of a scope that is gone, so rejoining starts fresh.
  Future<void> forgetScope(String scope, VaultSession session) async {
    await changeScopeStates((states) {
      forgottenScopes.add(scope);
      restartedScopes.remove(scope);
      return states..remove(scope);
    }, session);
    if (!ref.mounted) return;
    _update(state._with(status: {...state.status}..remove(scope), leftSpaces: {...state.leftSpaces}..remove(scope)));
  }

  /// The states [restartScope] set since the scheduler's run began, which that run must not write over.
  final restartedScopes = <String, ScopeState>{};

  /// The scopes [forgetScope] dropped since the run under way began, which that run must not write back.
  final forgottenScopes = <String>{};

  /// Makes the next run of the server space [space] a first sync, for a space the server stopped listing and for one an
  /// item was taken home from: what the scope held goes, and the cache of its items, so what is missing on this phone is
  /// never written as a deletion to the other members when the space is listed again. The scope itself stays, which keeps
  /// the offer to remove its entries from the phone, and so does what the cache records of deleted items, which refuses an
  /// old copy of one served again. The ids the cache held are kept with the scope ([sentToSpace]). Returns the scope's
  /// state as it is now, or null when it has none.
  Future<ScopeState?> restartScope(String space, VaultSession session) async {
    final uuid = serverSpaceUuidOrNull(space);
    final (cache, readable) = await _spaceCache(uuid, session);
    ScopeState? state;
    await changeScopeStates((states) {
      var changed = false;
      for (final key in {space, ?uuid}) {
        final held = states[key];
        if (held == null) continue;
        final next = ScopeState(
          known: const [],
          extra: {
            if (!readable || held.extra[_sentUnknown] == true) _sentUnknown: true,
            if (readable)
              _sent: [
                ...{..._recorded(held), ..._cached(cache)},
              ],
            // The files that never went up are still only here
            if (held.extra[kmUnsentFilesKey] case final Object unsent) kmUnsentFilesKey: unsent,
          },
        );
        restartedScopes[key] = next;
        if (held == next) continue;
        states[key] = next;
        changed = true;
      }
      state = states[space] ?? (uuid == null ? null : states[uuid]);
      return changed ? states : null;
    }, session);
    if (uuid == null || (readable && cache.items.isEmpty && cache.staged.isEmpty && cache.cursor == null && cache.manifest == null)) {
      return state;
    }
    // An id that was made again and is live is no deletion any more, which a later restore of the server would read it as
    final live = [
      for (final MapEntry(key: id, value: item) in cache.items.entries)
        if (!item.deleted && item.heldSince == null) uuidBytes(id),
    ];
    await KmCacheStore(
      kmSpaceCacheKey(uuid),
      load: (key) => _vault.loadEncryptedValue(key, session),
      save: (key, value) => _vault.saveEncryptedValue(key, value, session),
      flush: _vault.flush,
    ).write(KmCache(deleted: cache.deleted.without(live), lost: cache.lost, extra: cache.extra));
    return state;
  }

  /// The ids given anew since the run under way began, which it puts into the states it saves ([withNewIdsIn]).
  final renamedIds = <String, String>{};

  /// Says of the new ids in [renamed] what the scopes' states say of the old ones ([withNewIdsIn]).
  Future<void> renameInScopes(Map<String, String> renamed, VaultSession session) async {
    renamedIds.addAll(renamed);
    await changeScopeStates((stored) {
      // An item just put in a space may not be saved in its states yet: its collection follows from what was recorded. Where
      // the new id is in a collection already (the two entries are joined), it stays there
      for (final MapEntry(key: scope, value: ids) in placedIds.entries) {
        final there = spaceCollectionsOf(stored[scope]?.extra ?? const {});
        for (final MapEntry(:key, :value) in renamed.entries) {
          if (ids[key] case final collection? when !there.containsKey(value)) ids.putIfAbsent(value, () => collection);
        }
      }
      final states = withPlaced(stored);
      var changed = placedIds.isNotEmpty;
      for (final MapEntry(:key, value: held) in states.entries.toList()) {
        final next = withNewIdsIn(held, renamed);
        if (identical(next, held)) continue;
        states[key] = next;
        changed = true;
      }
      return changed ? states : null;
    }, session);
  }

  /// [held] with each new id of [renamed] in the collection its old id is in: a space puts an entry it has no collection for
  /// in its first one, which more members may read. The old ids keep theirs, for a change that is not saved.
  static ScopeState withNewIdsIn(ScopeState held, Map<String, String> renamed) {
    final at = spaceCollectionsOf(held.extra);
    if (!at.keys.any(renamed.containsKey)) return held;
    final moved = spaceExtraWithNewIds(held.extra, renamed);
    final seen = spaceSeenCollectionsOf(held.extra);
    return ScopeState(
      known: held.known,
      lastSyncAt: held.lastSyncAt,
      extra: withSpaceCollections(held.extra, {
        ...at,
        ...spaceCollectionsOf(moved),
      }, seen: seen == null ? null : {...seen, ...?spaceSeenCollectionsOf(moved)}),
      deletedAt: held.deletedAt,
    );
  }

  /// The collection picked for items put in a server space, by space and item, until a run has saved it.
  final placedIds = <String, Map<String, String>>{};

  /// Records that the items [ids] (each with its collection) were put in the space [space], and saves it: a space whose
  /// first run hasn't ended has no state yet, and one is made for it.
  Future<void> placeInScope(String space, Map<String, String> ids, VaultSession session) async {
    (placedIds[space] ??= {}).addAll(ids);
    // [ids] over them again: a run that ended meanwhile has taken them out of [placedIds]
    await changeScopeStates((states) => _placing(withPlaced(states), space, ids), session);
  }

  /// [states] with what [placedIds] says of each scope's items, a state made for a scope that has none.
  Map<String, ScopeState> withPlaced(Map<String, ScopeState> states) {
    var next = states;
    for (final MapEntry(:key, :value) in placedIds.entries) {
      if (value.isNotEmpty) next = _placing(next, key, value);
    }
    return next;
  }

  static Map<String, ScopeState> _placing(Map<String, ScopeState> states, String scope, Map<String, String> ids) {
    final held = states[scope] ?? const ScopeState(known: []);
    return {
      ...states,
      scope: ScopeState(
        known: held.known,
        lastSyncAt: held.lastSyncAt,
        extra: withSpaceCollections(held.extra, {...spaceCollectionsOf(held.extra), ...ids}),
        deletedAt: held.deletedAt,
      ),
    };
  }

  /// The ids of the entries the server space [space] is known to have had, or null when that can't be told. An entry of the
  /// space that isn't among them was never written there: this phone holds its only copy.
  Future<Set<String>?> sentToSpace(String space, VaultSession session) async {
    final uuid = serverSpaceUuidOrNull(space);
    final (cache, readable) = await _spaceCache(uuid, session);
    final states = await loadScopeStates(session);
    final held = states[space] ?? (uuid == null ? null : states[uuid]);
    if (!readable || held?.extra[_sentUnknown] == true) return null;
    return {if (held != null) ..._recorded(held), ..._cached(cache)};
  }

  static const _sent = 'sentIds';
  static const _sentUnknown = 'sentIdsUnknown';

  static List<String> _recorded(ScopeState state) => [if (state.extra[_sent] case final List<Object?> ids) ...ids.whereType<String>()];

  static Iterable<String> _cached(KmCache cache) => [for (final item in cache.items.values) ?item.entryId];

  /// The cache of the space's items, and whether it opened: one that won't is read as empty.
  Future<(KmCache, bool)> _spaceCache(String? uuid, VaultSession session) async {
    if (uuid == null) return (KmCache.fromJson(null), true);
    try {
      return (KmCache.fromJson(await _vault.loadEncryptedValue(kmSpaceCacheKey(uuid), session)), true);
    } on SessionWipedError {
      rethrow;
    } catch (_) {
      return (KmCache.fromJson(null), false);
    }
  }

  /// A scheduler may report after the tree is gone (it is stopped a moment after the screens), so nothing here touches the state of a
  /// notifier that was disposed.
  void setScopeStatus(String scope, ScopeStatus status) {
    if (ref.mounted) _update(state._with(status: {...state.status, scope: status}));
  }

  /// The person signed in again: that the session is over is not said any more, while the sync that follows runs.
  void signedInAgain() {
    if (!ref.mounted) return;
    _update(
      state._with(
        status: {
          for (final MapEntry(:key, :value) in state.status.entries)
            key: needsSignIn(value.problem) ? ScopeStatus(lastSyncAt: value.lastSyncAt, unsent: value.unsent) : value,
        },
      ),
    );
  }

  void setLeftSpaces(Set<String> spaces) {
    if (ref.mounted) _update(state._with(leftSpaces: spaces));
  }

  void setUnchangedSpaces(Set<String> spaces) {
    if (ref.mounted) _update(state._with(unchangedSpaces: spaces));
  }

  void setRunning(bool running) {
    if (ref.mounted && state.running != running) _update(state._with(running: running));
  }

  /// What the user decided about a run that stopped before
  /// removing many entries, until a sync goes through with it.
  RemovalChoice? get removalChoice => _removalChoice;

  /// Syncs again with the user's decision about the removals.
  void decideRemovals(RemovalChoice choice) {
    _removalChoice = choice;
    requestSync();
  }

  /// Forgets the decision, once a sync went through with it.
  void clearRemovalChoice() => _removalChoice = null;

  /// Whether the person said to start the WebDAV sync file of [scope] again from this device, which the next run of it does (see
  /// [SyncProblem.missing]), until a run of it goes through.
  bool restartsFile(String scope) => _restartFiles.contains(scope);

  /// Syncs again, and lets the run of [scope] write a new file where the one this device saw is gone. The other devices' deletions
  /// that file held may come back. One run only: [clearMissingFileChoice] ends it.
  void decideMissingFile(String scope) {
    _restartFiles.add(scope);
    requestSync();
  }

  /// Forgets the decision of [scope], once a run went through with it.
  void clearMissingFileChoice(String scope) => _restartFiles.remove(scope);

  final _moving = <String>{};

  /// Whether a move of the WebDAV space [space] to Klavidor Server runs on this phone now. The scheduler leaves such a space alone:
  /// the move is copying its entries, and a run that merged the file meanwhile would change them, or write its own note over the
  /// move's. Kept in memory only: a phone that stopped midway syncs the file again, and the move runs again from the button.
  bool isMoving(String space) => _moving.contains(space);

  /// Says that a move of [space] started ([moving] true) or ended.
  void setMoving(String space, {required bool moving}) {
    if (moving) {
      _moving.add(space);
    } else {
      _moving.remove(space);
    }
  }

  /// Asks the scheduler to sync as soon as it can ("Sync now", or settings changed). [changed] when the server only told of a
  /// change made elsewhere: the server spaces it didn't touch are left out.
  void requestSync({bool changed = false}) {
    for (final listener in [..._requests]) {
      listener(changed: changed);
    }
  }

  /// Calls [listener] on each [requestSync]; returns the call that stops it.
  VoidCallback onSyncRequest(void Function({bool changed}) listener) {
    _requests.add(listener);
    return () => _requests.remove(listener);
  }
}

/// Where the phone is while the vault's home server is away, or null while it is on the home: the replica in
/// use and since when. Klavidor Server sync reports it after each run, and the sync sheet shows it. It starts
/// again from null whenever the vault locks or opens.
final kemlockAwayProvider = NotifierProvider<KemlockAway, KmAway?>(KemlockAway.new);

class KemlockAway extends Notifier<KmAway?> {
  @override
  KmAway? build() {
    ref.watch(vaultControllerProvider.select((state) => state.session));
    return null;
  }

  void set(KmAway? away) {
    if (ref.mounted) state = away;
  }
}

/// The open vault's Klavidor Server host, the one the scheduler runs, so approvals and the devices list use the
/// server (and replica) a sync is using. Null while the vault is locked or offline mode has stopped sync.
final kemlockHostProvider = NotifierProvider<KemlockHostHolder, KmHost?>(KemlockHostHolder.new);

class KemlockHostHolder extends Notifier<KmHost?> {
  @override
  KmHost? build() {
    // Another vault, or offline mode, is another host: the one set for them follows this being reset
    ref.watch(vaultControllerProvider.select((state) => state.session));
    ref.watch(offlineProvider);
    return null;
  }

  void set(KmHost? host) {
    if (ref.mounted) state = host;
  }
}

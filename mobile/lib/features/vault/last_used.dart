import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../vault/new_ids.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_store.dart' show VaultSession;

/// Where a vault's last-used times are kept: on this phone only, sealed to the vault's key pair like its other values (they say
/// which items were opened, copied or filled and when, so they are no more public than the items), never synced, exported or
/// uploaded. `{"<item id>": <epoch ms>}`. A plain value an older version wrote under the same key is sealed the first time it is read.
const keyLastUsed = 'backmycodes_last_used';

/// The most items it remembers; the least recently used are forgotten past it.
const lastUsedKept = 5000;

/// Within this long an item's time is not written again, so copying a password and then a username writes once.
const _rewriteAfter = Duration(seconds: 30);

/// Whether [raw] is a value sealed to the vault's key pair (`saveEncryptedValue`): a JSON object of exactly `kemCT`, `nonce` and
/// `ct` as strings. The times' own plain form is keyed by item ids and never has that shape.
bool _looksSealed(String raw) {
  try {
    final value = jsonDecode(raw);
    return value is Map && value.length == 3 && value['kemCT'] is String && value['nonce'] is String && value['ct'] is String;
  } on FormatException {
    return false;
  }
}

/// When each item of the open vault was last opened or copied on this phone, by item id (epoch ms), which the Vault tab sorts by
/// under "Last used". It stays local: another phone has its own. It is read when the vault opens, and empty until then and while it
/// is locked. Times of items the vault no longer holds are forgotten as it is read and as one is written.
class LastUsedNotifier extends Notifier<Map<String, int>> {
  Future<Map<String, int>>? _loading;
  VaultSession? _loadedFor;
  Future<void> _pending = Future.value();

  @override
  Map<String, int> build() {
    _loading = null;
    _loadedFor = null;
    _pending = Future.value();
    // Another vault being opened rebuilds this
    watchActiveVault(ref);
    final session = ref.watch(vaultControllerProvider.select((state) => state.session));
    if (session != null) Future.microtask(_current);
    return const {};
  }

  /// Completes when the open vault's times are read.
  Future<void> get ready => _current();

  /// Completes when what [record] and [clear] were asked to do has been written.
  Future<void> get idle => _pending;

  /// The times, once read for the open vault; empty while it is locked.
  Future<Map<String, int>> _current() {
    if (!ref.mounted) return Future.value(const {});
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return Future.value(const {});
    if (identical(_loadedFor, session) && _loading != null) return _loading!;
    _loadedFor = session;
    return _loading = _read(session).then((times) {
      // What was recorded while it was being read is newer
      if (identical(_loadedFor, session) && ref.mounted) state = _kept({...times, ...state});
      return state;
    });
  }

  Future<Map<String, int>> _read(VaultSession session) async {
    final store = ref.read(keyValueStoreProvider);
    final vault = ref.read(vaultStoreProvider);
    final raw = store.getItem(ref.read(vaultRegistryProvider).vaultKey(keyLastUsed));
    if (raw == null || raw.isEmpty) return const {};
    try {
      if (_looksSealed(raw)) return _parse(await vault.loadEncryptedValue(keyLastUsed, session));
      // An older version kept them in the clear under the same key: sealing overwrites it
      final plain = parseLastUsed(raw);
      await _write(plain, session);
      return plain;
    } on Object {
      // What can't be opened is left as it is and read as nothing, rather than written over
      return const {};
    }
  }

  Future<void> _write(Map<String, int> times, VaultSession session) async {
    final vault = ref.read(vaultStoreProvider);
    if (times.isEmpty) {
      vault.removeEncryptedValue(keyLastUsed);
    } else {
      await vault.saveEncryptedValue(keyLastUsed, times, session);
    }
  }

  /// Moves the times of items given a new id to it.
  Future<void> follow() => _pending = _pending
      .then((_) async {
        final session = ref.read(vaultControllerProvider).session;
        if (session == null) return;
        await _current();
        if (!ref.mounted) return;
        final next = _kept(state);
        if (mapEquals(next, state)) return;
        state = next;
        await _write(next, session);
      })
      .catchError((Object _) {});

  /// [times] without the items the open vault no longer holds, and no more than [lastUsedKept] of the newest.
  Map<String, int> _kept(Map<String, int> times) {
    final held = _itemIds(ref.read(vaultControllerProvider));
    final renamed = ref.read(newIdsProvider);
    final kept = <String, int>{};
    // An item given a new id keeps its time. Joined with one already under that id, it takes the time of that one: the times
    // under an id no entry has are read first, and an entry's own goes over them
    for (final moved in const [true, false]) {
      for (final MapEntry(:key, :value) in times.entries) {
        final id = held.contains(key) ? key : currentIdIn(renamed, key);
        if (held.contains(id) && (id != key) == moved) kept[id] = moved ? max(value, kept[id] ?? 0) : value;
      }
    }
    if (kept.length <= lastUsedKept) return kept;
    final newest = kept.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return {for (final entry in newest.take(lastUsedKept)) entry.key: entry.value};
  }

  /// Notes that the item [id] was used now. A hidden vault keeps nothing: it must leave no trace on the phone, and the times are one.
  void record(String id) {
    if (id.isEmpty || ref.read(vaultControllerProvider).vault.hidden) return;
    _pending = _pending.then((_) => _record(id)).catchError((Object _) {});
  }

  Future<void> _record(String id) async {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return;
    await _current();
    if (!ref.mounted) return;
    final now = ref.read(clockProvider)().millisecondsSinceEpoch;
    final before = state[id];
    if (before != null && now - before < _rewriteAfter.inMilliseconds) return;
    final next = _kept({...state, id: now});
    state = next;
    await _write(next, session);
  }

  /// Forgets every time, as the vault's history is cleared.
  void clear() {
    if (!ref.mounted) return;
    state = const {};
    _pending = _pending
        .then((_) async {
          if (ref.mounted) ref.read(vaultStoreProvider).removeEncryptedValue(keyLastUsed);
        })
        .catchError((Object _) {});
  }
}

final lastUsedProvider = NotifierProvider<LastUsedNotifier, Map<String, int>>(LastUsedNotifier.new);

/// The ids of every item the vault holds, the Trash's too (an item restored from it keeps its time).
Set<String> _itemIds(VaultState vault) => {
  for (final item in vault.allAccounts) item.id,
  for (final item in vault.backupServices) item.id,
  for (final item in vault.allLogins) item.id,
  for (final item in vault.allCards) item.id,
  for (final item in vault.allIdentities) item.id,
  for (final item in vault.allNotes) item.id,
  for (final item in vault.allKeys) item.id,
  for (final item in vault.allPasskeys) item.id,
  for (final item in vault.allFiles) item.id,
  for (final item in vault.contacts) item.id,
  for (final item in vault.keyAccounts) item.id,
};

Map<String, int> _parse(Object? json) {
  if (json is! Map<String, Object?>) return {};
  return {
    for (final MapEntry(:key, :value) in json.entries)
      if (value is int) key: value,
  };
}

/// The times a stored value holds; a value that isn't `{id: ms}` holds none, and an entry of the wrong type is passed over.
Map<String, int> parseLastUsed(String? stored) {
  if (stored == null) return {};
  try {
    return _parse(jsonDecode(stored));
  } on FormatException {
    return {};
  }
}

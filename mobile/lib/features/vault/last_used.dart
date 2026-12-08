import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../../vault/vault_providers.dart';

/// Where a vault's last-used times are kept: on this phone only, in the clear like its preferences, never synced, exported or
/// uploaded. `{"<item id>": <epoch ms>}`. They hold no secret: only when an item was last opened, copied or filled by this phone.
const keyLastUsed = 'backmycodes_last_used';

/// The most items it remembers; the least recently used are forgotten past it.
const lastUsedKept = 5000;

/// Within this long an item's time is not written again, so copying a password and then a username writes once.
const _rewriteAfter = Duration(seconds: 30);

/// When each item of the active vault was last opened or copied on this phone, by item id (epoch ms), which the Vault tab
/// sorts by under "Last used". It stays local: another phone has its own.
class LastUsedNotifier extends Notifier<Map<String, int>> {
  @override
  Map<String, int> build() {
    final key = watchActiveVault(ref).vaultKey(keyLastUsed);
    watchKeys(ref, [key]);
    return parseLastUsed(ref.watch(keyValueStoreProvider).getItem(key));
  }

  /// Notes that the item [id] was used now.
  void record(String id) {
    if (id.isEmpty) return;
    final store = ref.read(keyValueStoreProvider);
    final key = ref.read(vaultRegistryProvider).vaultKey(keyLastUsed);
    final now = ref.read(clockProvider)().millisecondsSinceEpoch;
    // Read from storage, which is what the active vault holds even before a switch has rebuilt the state
    final held = parseLastUsed(store.getItem(key));
    final before = held[id];
    if (before != null && now - before < _rewriteAfter.inMilliseconds) return;
    held[id] = now;
    if (held.length > lastUsedKept) {
      final newest = held.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      held
        ..clear()
        ..addEntries(newest.take(lastUsedKept));
    }
    store.setItem(key, jsonEncode(held));
  }

  /// Forgets every time, as the vault's history is cleared.
  void clear() => ref.read(keyValueStoreProvider).removeItem(ref.read(vaultRegistryProvider).vaultKey(keyLastUsed));
}

final lastUsedProvider = NotifierProvider<LastUsedNotifier, Map<String, int>>(LastUsedNotifier.new);

/// The times a stored value holds; a value that isn't `{id: ms}` holds none, and an entry of the wrong type is passed over.
Map<String, int> parseLastUsed(String? stored) {
  if (stored == null) return {};
  try {
    final json = jsonDecode(stored);
    if (json is! Map<String, Object?>) return {};
    return {
      for (final MapEntry(:key, :value) in json.entries)
        if (value is int) key: value,
    };
  } on FormatException {
    return {};
  }
}

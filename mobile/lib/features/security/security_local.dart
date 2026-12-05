// What the security reports keep on this phone and never sync (docs/security-reports.md, sections 6 and 7): whether this
// device agreed to send Pwned Passwords requests while the synced `leakCheck` is on, and the dismissals of findings on shared
// items the member may not edit. Both are in the vault's own storage keys, in the clear like `Prefs`: they hold a choice and
// random item ids, nothing of an item. A vault's removal deletes them with the rest of its keys.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/leak_check_confirmation.dart' show keyReportLeakCheckConfirm;
import 'package:kemlock_core/models/health_ignore.dart';

import '../../core/providers.dart';
import '../../vault/vault_providers.dart';

/// Where this device keeps its answer to the exposed-password check, `confirmed` or `declined`: core's key (`LeakCheckConfirmation`),
/// with the vault's suffix, so a vault of another account asks for itself.
const keyLeakConfirmation = keyReportLeakCheckConfirm;

/// Where this device keeps the dismissals of findings on items it may not edit:
/// `{"<item id>": {"<kind>": {"at": 1764000000000, "context": ""}}}`.
const keyLocalHealthIgnore = 'backmycodes_health_ignore_local';

/// What this device answered when the synced exposed-password check came on.
enum DeviceLeakChoice {
  /// Not asked yet: nothing is sent from this device while the synced setting is on.
  notAsked,

  /// "Turn on here": this device sends requests while the synced setting is on.
  confirmed,

  /// "Not on this device": a decline that leaves the synced setting alone for the other devices.
  declined;

  /// The stored word, or null for [notAsked], which is stored as nothing.
  String? get word => switch (this) {
    DeviceLeakChoice.notAsked => null,
    DeviceLeakChoice.confirmed => 'confirmed',
    DeviceLeakChoice.declined => 'declined',
  };

  static DeviceLeakChoice parse(String? raw) => switch (raw) {
    'confirmed' => DeviceLeakChoice.confirmed,
    'declined' => DeviceLeakChoice.declined,
    _ => DeviceLeakChoice.notAsked,
  };
}

/// This device's answer for the open vault; it follows the storage key, so a sign-out or a switch of vault reads another.
class DeviceLeakChoiceNotifier extends Notifier<DeviceLeakChoice> {
  @override
  DeviceLeakChoice build() {
    final key = watchActiveVault(ref).vaultKey(keyLeakConfirmation);
    watchKeys(ref, [key]);
    return DeviceLeakChoice.parse(ref.watch(keyValueStoreProvider).getItem(key));
  }

  /// Records [choice]; [DeviceLeakChoice.notAsked] clears it, as a synced setting turning false does on every device.
  void set(DeviceLeakChoice choice) {
    final store = ref.read(keyValueStoreProvider);
    final key = ref.read(vaultRegistryProvider).vaultKey(keyLeakConfirmation);
    final word = choice.word;
    if (word == null) {
      store.removeItem(key);
    } else {
      store.setItem(key, word);
    }
  }
}

final deviceLeakChoiceProvider = NotifierProvider<DeviceLeakChoiceNotifier, DeviceLeakChoice>(DeviceLeakChoiceNotifier.new);

/// The dismissals this device holds for items it may not edit, by item id and then finding kind.
typedef LocalHealthIgnore = Map<String, Map<String, HealthIgnoreEntry>>;

LocalHealthIgnore parseLocalHealthIgnore(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    final json = jsonDecode(raw);
    if (json is! Map<String, Object?>) return const {};
    return {
      for (final MapEntry(:key, :value) in json.entries)
        if (value is Map<String, Object?>)
          key: {
            for (final MapEntry(key: kind, value: entry) in value.entries)
              if (HealthIgnoreEntry.fromJson(entry) case final parsed?) kind: parsed,
          },
    };
  } on FormatException {
    return const {};
  }
}

String encodeLocalHealthIgnore(LocalHealthIgnore ignores) => jsonEncode({
  for (final MapEntry(:key, :value) in ignores.entries)
    if (value.isNotEmpty) key: {for (final MapEntry(key: kind, value: entry) in value.entries) kind: entry.toJson()},
});

class LocalHealthIgnoreNotifier extends Notifier<LocalHealthIgnore> {
  @override
  LocalHealthIgnore build() {
    final key = watchActiveVault(ref).vaultKey(keyLocalHealthIgnore);
    watchKeys(ref, [key]);
    return parseLocalHealthIgnore(ref.watch(keyValueStoreProvider).getItem(key));
  }

  /// Dismisses a finding of [kind] on the item [itemId] on this device only.
  void dismiss(String itemId, String kind, HealthIgnoreEntry entry) {
    final store = ref.read(keyValueStoreProvider);
    final key = ref.read(vaultRegistryProvider).vaultKey(keyLocalHealthIgnore);
    final current = parseLocalHealthIgnore(store.getItem(key));
    store.setItem(
      key,
      encodeLocalHealthIgnore({
        ...current,
        itemId: {...?current[itemId], kind: entry},
      }),
    );
  }

  /// Takes the dismissal of [kind] on the item [itemId] back.
  void restore(String itemId, String kind) {
    final store = ref.read(keyValueStoreProvider);
    final key = ref.read(vaultRegistryProvider).vaultKey(keyLocalHealthIgnore);
    final current = parseLocalHealthIgnore(store.getItem(key));
    final held = current[itemId];
    if (held == null) return;
    store.setItem(
      key,
      encodeLocalHealthIgnore({
        ...current,
        itemId: {...held}..remove(kind),
      }),
    );
  }
}

final localHealthIgnoreProvider = NotifierProvider<LocalHealthIgnoreNotifier, LocalHealthIgnore>(LocalHealthIgnoreNotifier.new);

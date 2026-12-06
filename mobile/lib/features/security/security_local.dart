// What the security reports keep on this phone and never sync (docs/security-reports.md, sections 6 and 7): whether this
// device agreed to send Pwned Passwords requests while the synced `leakCheck` is on, and the dismissals of findings on shared
// items the member may not edit. Both are in the vault's own storage keys, in the clear like `Prefs`: they hold a choice and
// random item ids, nothing of an item. A vault's removal deletes them with the rest of its keys.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/leak_check_confirmation.dart';
import 'package:kemlock_core/models/health_ignore.dart';
import 'package:kemlock_core/models/report_settings.dart';

import '../../core/providers.dart';
import '../../core/storage/key_value_store.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_registry.dart' show VaultRegistry;
import 'report_settings.dart' show reportSettingsProvider;

/// Where this device keeps its answer to the exposed-password check: core's key (`LeakCheckConfirmation`), with the vault's
/// suffix, so a vault of another account asks for itself.
const keyLeakConfirmation = keyReportLeakCheckConfirm;

/// Where this device keeps the dismissals of findings on items it may not edit:
/// `{"<item id>": {"<kind>": {"at": 1764000000000, "context": ""}}}`.
const keyLocalHealthIgnore = 'backmycodes_health_ignore_local';

/// What this device answered when the synced exposed-password check came on.
enum DeviceLeakChoice {
  /// Not asked yet: nothing is sent from this device while the synced setting is on. Also an answer given before the synced setting
  /// was last turned on, which core's `choiceFor` doesn't count.
  notAsked,

  /// "Turn on here": this device sends requests while the synced setting is on.
  confirmed,

  /// "Not on this device": a decline that leaves the synced setting alone for the other devices.
  declined;

  static DeviceLeakChoice of(LeakCheckChoice? choice) => switch (choice) {
    null => DeviceLeakChoice.notAsked,
    LeakCheckChoice.confirmed => DeviceLeakChoice.confirmed,
    LeakCheckChoice.declined => DeviceLeakChoice.declined,
  };
}

/// The storage core's [LeakCheckConfirmation] writes to: the one key it uses, with the open vault's suffix put on it at each call.
class _VaultScopedStore implements KeyValueStore {
  const _VaultScopedStore(this._store, this._vaults);

  final KeyValueStore _store;
  final VaultRegistry _vaults;

  @override
  String? getItem(String key) => _store.getItem(_vaults.vaultKey(key));

  @override
  void setItem(String key, String value) => _store.setItem(_vaults.vaultKey(key), value);

  @override
  void removeItem(String key) => _store.removeItem(_vaults.vaultKey(key));

  @override
  List<String> storedKeys() => _store.storedKeys();

  @override
  Future<void> flush() => _store.flush();

  @override
  void Function() listen(String key, void Function() onChange) => _store.listen(_vaults.vaultKey(key), onChange);
}

/// This device's answer to the exposed-password check, for the open vault, in core's class: stamped with when the synced setting
/// was last changed, so an answer given before it was turned off and on again elsewhere counts as not asked.
final leakConfirmationProvider = Provider<LeakCheckConfirmation>(
  (ref) => LeakCheckConfirmation(_VaultScopedStore(ref.watch(keyValueStoreProvider), ref.watch(vaultRegistryProvider))),
);

/// This device's answer for the open vault, as the screens read it. It follows the storage key and the synced setting, so a
/// sign-out, a switch of vault, or the setting turning off and on again elsewhere reads another.
final deviceLeakChoiceProvider = Provider<DeviceLeakChoice>((ref) {
  watchKeys(ref, [watchActiveVault(ref).vaultKey(keyLeakConfirmation)]);
  return DeviceLeakChoice.of(ref.watch(leakConfirmationProvider).choiceFor(ref.watch(reportSettingsProvider)));
});

/// Records this device's answer, against the synced setting as it is when it is called: when this device turns the check on, write
/// the new synced value first.
class DeviceLeakAnswer {
  DeviceLeakAnswer(this._ref);

  final Ref _ref;

  LeakCheckConfirmation get _confirmation => _ref.read(leakConfirmationProvider);

  ReportSettings get _settings => _ref.read(reportSettingsProvider);

  /// "Turn on here".
  void confirm() => _confirmation.confirm(_settings);

  /// "Not on this device".
  void decline() => _confirmation.decline(_settings);

  /// Forgets the answer, as a synced setting turning false does on every device.
  void clear() => _confirmation.clear();

  /// Records [choice]; [DeviceLeakChoice.notAsked] clears it.
  void set(DeviceLeakChoice choice) => switch (choice) {
    DeviceLeakChoice.notAsked => clear(),
    DeviceLeakChoice.confirmed => confirm(),
    DeviceLeakChoice.declined => decline(),
  };
}

final deviceLeakAnswerProvider = Provider<DeviceLeakAnswer>(DeviceLeakAnswer.new);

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
          key: {for (final MapEntry(key: kind, value: entry) in value.entries) kind: ?HealthIgnoreEntry.fromJson(entry)},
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

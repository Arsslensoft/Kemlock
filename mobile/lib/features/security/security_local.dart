// What the security reports keep on this phone and never sync (docs/security-reports.md, sections 6 and 7): whether this
// device agreed to send Pwned Passwords requests while the synced `leakCheck` is on, and the dismissals of findings on shared
// items the member may not edit. Both are in the vault's own storage keys, and a vault's removal deletes them with the rest of
// them. The answer is a choice and a stamp, in the clear like `Prefs`; the dismissals name items, so they are sealed to the
// vault's key pair like the sync settings.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/leak_check_confirmation.dart';
import 'package:kemlock_core/models/health_ignore.dart';
import 'package:kemlock_core/models/report_settings.dart';

import '../../core/providers.dart';
import '../../core/storage/key_value_store.dart';
import '../../vault/new_ids.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../../vault/vault_registry.dart' show VaultRegistry;
import '../../vault/vault_store.dart' show VaultSession;
import 'report_settings.dart' show reportSettingsProvider;

/// Where this device keeps its answer to the exposed-password check: core's key (`LeakCheckConfirmation`), with the vault's
/// suffix, so a vault of another account asks for itself.
const keyLeakConfirmation = keyReportLeakCheckConfirm;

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

/// Where this device keeps the dismissals of findings on items it may not edit:
/// `{"<item id>": {"<kind>": {"at": 1764000000000, "context": ""}}}`.
const keyLocalHealthIgnore = 'backmycodes_health_ignore_local';

/// The dismissals this device holds for items it may not edit, by item id and then finding kind.
typedef LocalHealthIgnore = Map<String, Map<String, HealthIgnoreEntry>>;

LocalHealthIgnore parseLocalHealthIgnore(String? raw) {
  if (raw == null || raw.isEmpty) return const {};
  try {
    return parseLocalHealthIgnoreJson(jsonDecode(raw));
  } on FormatException {
    return const {};
  }
}

LocalHealthIgnore parseLocalHealthIgnoreJson(Object? json) {
  if (json is! Map<String, Object?>) return const {};
  return {
    for (final MapEntry(:key, :value) in json.entries)
      if (value is Map<String, Object?>)
        key: {for (final MapEntry(key: kind, value: entry) in value.entries) kind: ?HealthIgnoreEntry.fromJson(entry)},
  };
}

Map<String, Object?> localHealthIgnoreToJson(LocalHealthIgnore ignores) => {
  for (final MapEntry(:key, :value) in ignores.entries)
    if (value.isNotEmpty) key: {for (final MapEntry(key: kind, value: entry) in value.entries) kind: entry.toJson()},
};

/// Whether [raw] is a value sealed to the vault's key pair (`saveEncryptedValue`): a JSON object of exactly `kemCT`, `nonce` and
/// `ct` as strings, as core's `sealedValueKeys` finds them. The dismissals' own plain form is keyed by item ids and never has that
/// shape.
bool _looksSealed(String raw) {
  try {
    final value = jsonDecode(raw);
    return value is Map && value.length == 3 && value['kemCT'] is String && value['nonce'] is String && value['ct'] is String;
  } on FormatException {
    return false;
  }
}

/// The open vault's dismissals on this device, sealed to its key pair like the sync settings: they name items, so they are read
/// when the vault opens and forgotten when it locks, and empty until then. A plain value an older version wrote is sealed the first
/// time it is read.
class LocalHealthIgnoreNotifier extends Notifier<LocalHealthIgnore> {
  Future<LocalHealthIgnore>? _loading;
  VaultSession? _loadedFor;

  @override
  LocalHealthIgnore build() {
    _loading = null;
    _loadedFor = null;
    final session = ref.watch(vaultControllerProvider.select((state) => state.session));
    if (session != null) Future.microtask(current);
    return const {};
  }

  /// The dismissals, once read for the open vault; empty while it is locked.
  Future<LocalHealthIgnore> current() {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return Future.value(const {});
    if (identical(_loadedFor, session) && _loading != null) return _loading!;
    _loadedFor = session;
    return _loading = _read(session).then((ignores) {
      if (identical(_loadedFor, session) && ref.mounted) state = ignores;
      return ignores;
    });
  }

  Future<LocalHealthIgnore> _read(VaultSession session) async {
    final store = ref.read(keyValueStoreProvider);
    final vault = ref.read(vaultStoreProvider);
    final raw = store.getItem(ref.read(vaultRegistryProvider).vaultKey(keyLocalHealthIgnore));
    if (raw == null) return const {};
    try {
      if (_looksSealed(raw)) return parseLocalHealthIgnoreJson(await vault.loadEncryptedValue(keyLocalHealthIgnore, session));
      // An older version kept them in the clear under the same key: sealing overwrites it
      final plain = parseLocalHealthIgnore(raw);
      await _write(plain, session);
      return plain;
    } on Object {
      // What can't be opened is left as it is and read as nothing, rather than written over
      return const {};
    }
  }

  Future<void> _write(LocalHealthIgnore ignores, VaultSession session) async {
    final json = localHealthIgnoreToJson(ignores);
    if (json.isEmpty) {
      ref.read(vaultStoreProvider).removeEncryptedValue(keyLocalHealthIgnore);
    } else {
      await ref.read(vaultStoreProvider).saveEncryptedValue(keyLocalHealthIgnore, json, session);
    }
  }

  Future<void> _change(LocalHealthIgnore Function(LocalHealthIgnore current) change) async {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return;
    final held = await current();
    // Locked while they were read: the storage is now another vault's, or about to be
    if (!_open(session)) return;
    final next = change(held);
    await _write(next, session);
    if (!_open(session)) return;
    _loading = Future.value(next);
    _loadedFor = session;
    state = next;
  }

  bool _open(VaultSession session) => ref.mounted && identical(ref.read(vaultControllerProvider).session, session);

  /// Moves the dismissals of items given a new id to it.
  Future<void> follow() async {
    final renamed = ref.read(newIdsProvider);
    try {
      if (!(await current()).keys.any(renamed.containsKey)) return;
      final ids = ref.read(newIdsProvider.notifier);
      await _change((held) {
        final next = <String, Map<String, HealthIgnoreEntry>>{};
        // Joined with the item already under its new id, an item's dismissals give way to that one's: its own are read last
        for (final moved in const [true, false]) {
          for (final MapEntry(:key, :value) in held.entries) {
            final id = ids.current(key);
            if ((id != key) == moved) next[id] = {...?next[id], ...value};
          }
        }
        return next;
      });
    } catch (_) {
      // Not saved: the finding shows again, to be dismissed again
    }
  }

  /// Dismisses a finding of [kind] on the item [itemId] on this device only.
  Future<void> dismiss(String itemId, String kind, HealthIgnoreEntry entry) => _change(
    (current) => {
      ...current,
      itemId: {...?current[itemId], kind: entry},
    },
  );

  /// Takes the dismissal of [kind] on the item [itemId] back.
  Future<void> restore(String itemId, String kind) => _change((current) {
    final held = current[itemId];
    if (held == null) return current;
    final rest = {...held}..remove(kind);
    return {...current}
      ..remove(itemId)
      ..addAll(rest.isEmpty ? const {} : {itemId: rest});
  });
}

final localHealthIgnoreProvider = NotifierProvider<LocalHealthIgnoreNotifier, LocalHealthIgnore>(LocalHealthIgnoreNotifier.new);

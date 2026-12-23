// Deleting one vault goes key by key, and what the phone keeps of it beside the storage goes after, so an app killed in
// the middle of it would leave some behind. A mark names the vault first and goes out once all of it ended, as an erase of
// every vault has one (`keyErasing`), and the next launch finishes the deletion.
import 'dart:convert';

import '../core/storage/key_value_store.dart';
import 'vault_registry.dart';

/// Names the vault being deleted: its id, the Kemlock Server account it synced with (empty when none) and the public key
/// its config held, `|` between them. The id alone would not do: the first vault made after it has the same one. The
/// `::` keeps the mark out of the first vault's own keys, which have no suffix, so deleting that vault doesn't delete the
/// mark with them.
const keyDeletingVault = 'backmycodes_deleting::vault';

/// The public key the config of the vault [id] holds, a new one for every vault made; empty when there is none to read.
String _publicKeyOf(KeyValueStore store, VaultRegistry vaults, String id) {
  try {
    final raw = store.getItem(vaults.vaultKey(keyConfig, id));
    final key = raw == null ? null : (jsonDecode(raw) as Map<String, Object?>)['publicKey'];
    return key is String ? key : '';
  } catch (_) {
    return '';
  }
}

/// [VaultRegistry.removeVaultData] of the vault [id], marked before it runs. The mark stays until [endVaultDeletion].
void removeVaultMarked(KeyValueStore store, VaultRegistry vaults, String id, {String? accountId}) {
  store.setItem(keyDeletingVault, '$id|${accountId ?? ''}|${_publicKeyOf(store, vaults, id)}');
  vaults.removeVaultData(id);
}

/// Takes the mark of the vault [id]'s deletion away: once nothing of it is left to remove, and when a vault is made under
/// the same id, which nothing of the deletion may then touch.
void endVaultDeletion(KeyValueStore store, String id) {
  if (store.getItem(keyDeletingVault)?.split('|').first == id) store.removeItem(keyDeletingVault);
}

/// Removes what is left stored of a vault whose deletion the app was killed in the middle of, and names it, with its
/// account; null when there was none. A vault now stored under that id with another public key is a later one: nothing of
/// it is removed, and the mark goes. Run at launch, before any vault opens. The mark stays until [endVaultDeletion].
({String id, String? accountId})? finishCutShortDelete(KeyValueStore store, VaultRegistry vaults) {
  final mark = store.getItem(keyDeletingVault)?.split('|');
  if (mark == null) return null;
  final id = mark.first;
  final current = _publicKeyOf(store, vaults, id);
  if (current.isNotEmpty && (mark.length < 3 || current != mark[2])) {
    store.removeItem(keyDeletingVault);
    return null;
  }
  vaults.removeVaultData(id);
  return (id: id, accountId: mark.length > 1 && mark[1].isNotEmpty ? mark[1] : null);
}

/// A vault an erase or a deletion removed, whose things beside the storage (autofill copy, attached files, hardware keys,
/// reminders) may still be on the phone: its id, the public key its config held and the Kemlock Server account it synced
/// with, when known.
typedef LeftVault = ({String id, String publicKey, String? account});

/// The vault whose deletion is marked, or null for none.
LeftVault? deletionUnderWay(KeyValueStore store) {
  final mark = store.getItem(keyDeletingVault)?.split('|');
  if (mark == null) return null;
  return (id: mark.first, publicKey: mark.length > 2 ? mark[2] : '', account: mark.length > 1 && mark[1].isNotEmpty ? mark[1] : null);
}

/// Stands while what an erase of every vault removes beside the storage is not all gone, so that a launch finishes it,
/// and names the vaults it removed; so does what is left of a deletion another one took the mark from. The storage itself
/// is erased under core's own mark. The `::` keeps it out of the first vault's keys, as [keyDeletingVault].
const keyErasingBeside = 'backmycodes_erasing::beside';

/// The vaults the mark names.
List<LeftVault> vaultsLeft(KeyValueStore store) {
  try {
    final list = jsonDecode(store.getItem(keyErasingBeside) ?? '');
    if (list is! List) return const [];
    return [
      for (final entry in list)
        if (entry case {'id': final String id, 'key': final String key})
          (id: id, publicKey: key, account: (entry as Map)['account'] as String?),
    ];
  } on FormatException {
    return const [];
  }
}

/// Puts the mark up, naming [left] beside those it already names.
void markVaultErase(KeyValueStore store, [Iterable<LeftVault> left = const []]) {
  final all = {...vaultsLeft(store), ...left};
  store.setItem(
    keyErasingBeside,
    jsonEncode([
      for (final vault in all) {'id': vault.id, 'key': vault.publicKey, 'account': ?vault.account},
    ]),
  );
}

/// Nothing of what the mark names is left.
void endVaultErase(KeyValueStore store) => store.removeItem(keyErasingBeside);

bool vaultEraseUnfinished(KeyValueStore store) => store.getItem(keyErasingBeside) != null;

/// Runs [erase], which removes every vault from [store], with the mark in place before the erase takes its own away, so a
/// kill at any point leaves one of the two. The erase removes every key, this mark among them, so it is written again as
/// each vault's config goes.
void eraseVaultsMarked(KeyValueStore store, VaultRegistry vaults, void Function() erase) {
  final left = <LeftVault>[
    ...vaultsLeft(store),
    ?deletionUnderWay(store),
    for (final id in vaults.allVaultIds()) (id: id, publicKey: _publicKeyOf(store, vaults, id), account: null),
  ];
  store.removeItem(keyErasingBeside);
  void mark() => markVaultErase(store, left);
  final stops = [for (final vault in left) store.listen(vaults.vaultKey(keyConfig, vault.id), mark)];
  try {
    erase();
  } finally {
    for (final stop in stops) {
      stop();
    }
    mark();
  }
}

/// The vaults the mark names that the storage still holds, under the same key: their removal never reached it.
List<String> vaultsStillStored(KeyValueStore store, VaultRegistry vaults) => [
  for (final vault in vaultsLeft(store))
    if (vault.publicKey.isNotEmpty && _publicKeyOf(store, vaults, vault.id) == vault.publicKey) vault.id,
];

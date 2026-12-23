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

/// Stands while what an erase of every vault removes beside the storage (hardware keys, autofill copies, stored files) is
/// not all gone, so that a launch finishes it. The storage itself is erased under core's own mark. The `::` keeps it
/// out of the first vault's keys, as [keyDeletingVault].
const keyErasingBeside = 'backmycodes_erasing::beside';

void markVaultErase(KeyValueStore store) => store.setItem(keyErasingBeside, '1');

/// The erase is over, or a vault is made, which nothing of the erase may then touch.
void endVaultErase(KeyValueStore store) => store.removeItem(keyErasingBeside);

bool vaultEraseUnfinished(KeyValueStore store) => store.getItem(keyErasingBeside) != null;

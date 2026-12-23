// Deleting one vault goes key by key, and what the phone keeps of it beside the storage goes after, so an app killed in
// the middle of it would leave some behind. A mark names the vault first and goes out once all of it ended, as an erase of
// every vault has one (`keyErasing`), and the next launch finishes the deletion.
import '../core/storage/key_value_store.dart';
import 'vault_registry.dart';

/// Names the vault being deleted, with the Kemlock Server account it synced with after a `|` when it had one. The `::`
/// keeps it out of the first vault's own keys, which have no suffix, so deleting that vault doesn't delete the mark with
/// them.
const keyDeletingVault = 'backmycodes_deleting::vault';

/// [VaultRegistry.removeVaultData] of the vault [id], marked before it runs. The mark stays until [endVaultDeletion].
void removeVaultMarked(KeyValueStore store, VaultRegistry vaults, String id, {String? accountId}) {
  store.setItem(keyDeletingVault, accountId == null ? id : '$id|$accountId');
  vaults.removeVaultData(id);
}

/// Takes the mark of the vault [id]'s deletion away, once nothing of it is left to remove.
void endVaultDeletion(KeyValueStore store, String id) {
  if (store.getItem(keyDeletingVault)?.split('|').first == id) store.removeItem(keyDeletingVault);
}

/// Removes what is left stored of a vault whose deletion the app was killed in the middle of, and names it, with its
/// account; null when there was none. Run at launch, before any vault opens. The mark stays until [endVaultDeletion].
({String id, String? accountId})? finishCutShortDelete(KeyValueStore store, VaultRegistry vaults) {
  final mark = store.getItem(keyDeletingVault)?.split('|');
  if (mark == null) return null;
  vaults.removeVaultData(mark.first);
  return (id: mark.first, accountId: mark.length > 1 ? mark[1] : null);
}

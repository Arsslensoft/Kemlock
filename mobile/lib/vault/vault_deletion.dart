// Deleting one vault goes key by key, so an app killed in the middle of it would leave some of the vault's values behind.
// A mark names the vault first and goes out last, as an erase of every vault has one (`keyErasing`), and the next launch
// finishes the deletion.
import '../core/storage/key_value_store.dart';
import 'vault_registry.dart';

/// Names the vault being deleted. The `::` keeps it out of the first vault's own keys, which have no suffix, so deleting
/// that vault doesn't delete the mark with them.
const keyDeletingVault = 'backmycodes_deleting::vault';

/// [VaultRegistry.removeVaultData] of the vault [id], marked while it runs.
void removeVaultMarked(KeyValueStore store, VaultRegistry vaults, String id) {
  store.setItem(keyDeletingVault, id);
  vaults.removeVaultData(id);
  store.removeItem(keyDeletingVault);
}

/// Finishes a deletion the app was killed in the middle of; true when there was one. Run at launch, before any vault opens.
bool finishCutShortDelete(KeyValueStore store, VaultRegistry vaults) {
  final id = store.getItem(keyDeletingVault);
  if (id == null) return false;
  vaults.removeVaultData(id);
  store.removeItem(keyDeletingVault);
  return true;
}

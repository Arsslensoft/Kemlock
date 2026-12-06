// Reads and writes the account's report settings in the vault (docs/security-reports.md, section 7): the one `settings` item, sealed
// to the vault's key pair like every list, through `VaultStore.saveEncryptedValue`, so a replacement of the key pair seals it again
// and the vault's removal deletes it. Named as the store's own `loadContacts` and `saveContacts` are: a store method of the same name
// takes precedence over these.
library;

import 'package:kemlock_core/models/report_settings.dart';

import 'vault_store.dart';

/// Where the settings list is kept, as the other lists are (`backmycodes_contact_data`).
const keySettingsData = 'backmycodes_settings_data';

extension ReportSettingsStore on VaultStore {
  /// The account's report settings; an empty list when none was ever saved.
  Future<List<ReportSettings>> loadSettings(VaultSession session) async {
    final stored = await loadEncryptedValue(keySettingsData, session);
    return [
      if (stored is List<Object?>)
        for (final json in stored)
          if (json is Map<String, Object?>) ReportSettings.fromJson(json),
    ];
  }

  Future<void> saveSettings(List<ReportSettings> settings, VaultSession session) =>
      saveEncryptedValue(keySettingsData, [for (final item in settings) item.toJson()], session);
}

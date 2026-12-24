// Klavidor-core's import merge, with what the app adds to replacing: what is in the Trash stays too, and an import that would
// wipe the codes with nothing is told apart.
library;

import 'package:kemlock_core/features/import/import_merge.dart' as core;

import 'package:kemlock_core/models/trash.dart';

import '../../models/backup_service.dart';
import '../../models/otp_account.dart';

export 'package:kemlock_core/features/import/import_merge.dart' hide mergeImport;

/// Whether replacing with [preview] would wipe the codes with nothing: it brings no code while the vault has live codes of its own
/// ([accounts] is every account), or it brings neither codes nor backup-code lists.
bool replacesWithNothing(core.ImportPreview preview, List<OtpAccount> accounts) =>
    preview.accounts.isEmpty &&
    (preview.backupServices.isEmpty || accounts.any((account) => (account.spaceId ?? '').isEmpty && !account.isTrashed));

/// Klavidor-core's `mergeImport`. In [core.ImportMode.replace], the vault's own entries in the Trash that the import doesn't bring
/// again stay there as well: they are out of the vault already, and replacing it doesn't delete them for good.
({List<OtpAccount> accounts, List<BackupService> backupServices, Map<String, String> accountIds}) mergeImport(
  core.ImportPreview preview, {
  required List<OtpAccount> accounts,
  required List<BackupService> services,
  required core.ImportMode mode,
  bool keepServices = false,
  String Function()? newId,
}) {
  final merged = core.mergeImport(preview, accounts: accounts, services: services, mode: mode, keepServices: keepServices, newId: newId);
  if (mode != core.ImportMode.replace) return merged;
  return (
    accounts: _keepingTrash(merged.accounts, accounts),
    backupServices: keepServices ? merged.backupServices : _keepingTrash(merged.backupServices, services),
    accountIds: merged.accountIds,
  );
}

List<T> _keepingTrash<T extends Trashable<T>>(List<T> replaced, List<T> current) {
  final ids = {for (final entry in replaced) entry.id};
  return [
    ...replaced,
    for (final entry in current)
      if (entry.isTrashed && !ids.contains(entry.id)) entry,
  ];
}

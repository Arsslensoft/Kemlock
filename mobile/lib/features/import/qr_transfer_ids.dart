/// A version 2 QR transfer keeps the ids of its codes and items (so a login still names its code), but the vault it comes into
/// may hold a different code under one of those ids, and merging matches codes by secret: both would stay, under one id. This gives
/// the codes and backup services that would clash new ids, and points the logins at the right code.
library;

import '../../core/ids.dart';
import '../../models/backup_service.dart';
import '../../models/otp_account.dart';
import '../../vault/qr_transfer.dart';
import '../duplicates/duplicate_rules.dart' show codeSecret, codesTagInput, sameBackupCodes;
import 'import_merge.dart' show movedLinks, movedLogins;

/// [transfer] ready to merge into a vault that holds [accounts] and [services]:
///
/// - a code the vault holds already (by secret) is left as it is, and the logins and links that named it name the held one;
/// - a code whose id the vault holds for a different code gets a new id, and the logins and links that named it follow;
/// - a backup service whose id the vault holds for a different list gets a new id.
///
/// A transfer of version 1 (new ids already) and one that clashes with nothing come back as they were.
QrTransfer withIdsFor(QrTransfer transfer, {required List<OtpAccount> accounts, required List<BackupService> services}) {
  final heldIds = {for (final account in accounts) account.id};
  final heldBySecret = <String, String>{};
  for (final account in accounts) {
    if (codeSecret(account) case final secret?) heldBySecret.putIfAbsent(secret, () => account.id);
  }
  final taken = {...heldIds};
  final remap = <String, String>{};
  final newAccounts = <OtpAccount>[];
  var changed = false;
  for (final account in transfer.accounts) {
    final secret = codeSecret(account);
    final held = secret == null ? null : heldBySecret[secret];
    if (held != null) {
      // Merged into the held code: its logins name that one
      if (held != account.id) remap[account.id] = held;
      newAccounts.add(account);
    } else if (taken.contains(account.id)) {
      final id = _fresh(taken);
      remap[account.id] = id;
      newAccounts.add(account.copyWith(id: id));
      changed = true;
    } else {
      taken.add(account.id);
      newAccounts.add(account);
    }
  }
  final heldServiceIds = {for (final service in services) service.id};
  final newServices = <BackupService>[];
  for (final service in transfer.backupServices) {
    // The core's sameBackupCodes counts one id as one list, which is what clashes here: under a held id the codes must be the same
    final sameList = services.any(
      (held) => held.id == service.id ? codesTagInput(held) == codesTagInput(service) : sameBackupCodes(held, service),
    );
    if (heldServiceIds.contains(service.id) && !sameList) {
      newServices.add(service.copyWith(id: _fresh({...heldServiceIds, ...taken})));
      changed = true;
    } else {
      newServices.add(service);
    }
  }
  if (!changed && remap.isEmpty) return transfer;
  return QrTransfer(
    accounts: movedLinks(newAccounts, remap),
    backupServices: movedLinks(newServices, remap),
    logins: movedLogins(transfer.logins, remap),
    cards: movedLinks(transfer.cards, remap),
    identities: movedLinks(transfer.identities, remap),
    notes: movedLinks(transfer.notes, remap),
    keys: movedLinks(transfer.keys, remap),
    passkeys: movedLinks(transfer.passkeys, remap),
    contacts: movedLinks(transfer.contacts, remap),
    version: transfer.version,
  );
}

String _fresh(Set<String> taken) {
  var id = newUuid();
  while (!taken.add(id)) {
    id = newUuid();
  }
  return id;
}

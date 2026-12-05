import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../vault/vault_controller.dart';
import '../security/security_report.dart';
import 'breach_list.dart';
import 'breach_scan.dart';

/// The breach list in use: the copy that ships with the app, or the one the online update stored if that is later (one list for
/// the alerts and for the compromised-websites report). Loaded on first watch, and again when an update stores a list.
final breachListProvider = FutureProvider<BreachList>((ref) async => (await ref.watch(reportListsProvider.future)).breaches.toBreachList());

/// The breaches of the open vault's accounts and backup-code lists; none while the vault
/// is locked or the list is still loading.
final breachFindingsProvider = Provider<BreachFindings>((ref) {
  final list = ref.watch(breachListProvider).value;
  final (unlocked, accounts, services) = ref.watch(
    vaultControllerProvider.select((vault) => (vault.isUnlocked, vault.accounts, vault.backupServices)),
  );
  if (list == null || !unlocked) return BreachFindings.none;
  return scanBreaches(accounts, services, list);
});

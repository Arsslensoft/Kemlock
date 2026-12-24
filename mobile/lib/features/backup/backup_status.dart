import '../../vault/vault_controller.dart';

/// Unbacked entries it takes before the Codes and Vault tabs suggest a backup.
const nudgeAt = 3;

/// When each item of the vault was added (epoch ms): every kind a backup holds, without what is in the Trash.
Iterable<int> addedTimes(VaultState state) => [
  for (final entry in state.accounts) entry.addedAt,
  for (final entry in state.backupServices) entry.addedAt,
  for (final entry in state.keys) entry.addedAt,
  for (final entry in state.notes) entry.addedAt,
  for (final entry in state.passkeys) entry.addedAt,
  for (final entry in state.keyAccounts) entry.addedAt,
  for (final entry in state.contacts) entry.addedAt,
  for (final entry in state.logins) entry.addedAt,
  for (final entry in state.cards) entry.addedAt,
  for (final entry in state.identities) entry.addedAt,
  for (final entry in state.files) entry.addedAt,
];

/// How many items were added after [since] (epoch ms), i.e. are missing from the last backup. Everything counts when [since]
/// is null.
int entriesSince(Iterable<int> addedAt, int? since) => addedAt.where((at) => since == null || at > since).length;

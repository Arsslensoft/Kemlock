import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/backup_service.dart';
import '../../models/otp_account.dart';
import '../../platform/secret_clipboard.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import 'add_backup_service_sheet.dart';
import 'backup_service_card.dart';
import 'coverage_card.dart';

/// The recovery codes, under the codes they rescue on the Codes tab (they had a tab of their own, `routes/backup.tsx`): the
/// coverage check and a card per service, one open at a time; with none yet, one row that adds the first, over the check. "Use next code" copies the first
/// unused code and crosses it off, with Undo in the toast. The page says which card is open, so a link can open one.
///
/// Nothing here watches the clock: the page above it changes every second.
class RecoveryCodes extends ConsumerWidget {
  const RecoveryCodes({
    super.key,
    required this.accounts,
    required this.services,
    required this.openId,
    required this.onToggle,
    required this.cardKey,
    this.searching = false,
  });

  final List<OtpAccount> accounts;

  /// The services to show: every one, or those a search found. None shows the row that adds the first.
  final List<BackupService> services;

  /// A search is on: the matching cards alone, without the coverage check.
  final bool searching;

  /// The service whose card is open, or null: codes stay covered until a card is opened.
  final String? openId;

  /// Opens the card of this service, or shuts it when it is open.
  final ValueChanged<String> onToggle;

  /// The key of a service's card, which the page scrolls to.
  final Key Function(String id) cardKey;

  /// Copies the next unused code and crosses it off, with an Undo in the toast.
  Future<void> _takeNextCode(BuildContext context, WidgetRef ref, BackupService service) async {
    final index = service.codes.indexWhere((code) => !code.used);
    if (index == -1) return;
    if (!await ref.read(secretClipboardProvider).copy(service.codes[index].code) || !context.mounted) return;
    final vault = ref.read(vaultControllerProvider.notifier);
    unawaited(vault.setBackupCodeUsed(service.id, index, true));
    ref
        .read(toastsProvider.notifier)
        .show(
          context.t('backup.usedToast'),
          actionLabel: context.t('backup.undo'),
          onAction: () => unawaited(vault.setBackupCodeUsed(service.id, index, false)),
        );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    VaultController vault() => ref.read(vaultControllerProvider.notifier);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionLabel(context.t('app.tab.backupCodes'), padding: const EdgeInsets.fromLTRB(6, 28, 6, 8)),
        if (services.isEmpty)
          GroupCard(
            child: GroupRow(
              first: true,
              icon: const Icon(Icons.confirmation_number_outlined),
              primary: context.t('backup.addRow'),
              secondary: context.t('backup.addRow.hint'),
              onTap: () => unawaited(showAddBackupServiceSheet(context)),
            ),
          ),
        // With no recovery codes at all it says which accounts have none saved, which is every one
        if (!searching)
          CoverageCard(
            accounts: accounts,
            backupServices: services,
            onAddCodes: (name) => unawaited(showAddBackupServiceSheet(context, initialName: name)),
            onNoCodes: (account) => unawaited(vault().updateAccount(account.copyWith(noBackupCodes: true))),
          ),
        for (final (i, service) in services.indexed)
          BackupServiceCard(
            key: cardKey(service.id),
            index: i,
            service: service,
            open: openId == service.id,
            onToggle: () => onToggle(service.id),
            onUpdate: (updated, {collection, from}) =>
                unawaited(vault().updateBackupService(updated, collection: collection, from: from)),
            onDelete: (id) => unawaited(vault().deleteBackupService(id)),
            onUseNext: (service) => unawaited(_takeNextCode(context, ref, service)),
          ),
      ],
    );
  }
}

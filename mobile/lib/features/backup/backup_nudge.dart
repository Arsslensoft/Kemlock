import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../export/export_sheet.dart';
import '../settings/prefs.dart';
import 'backup_status.dart';

/// Reminds the user that recently added codes and recovery codes aren't in any backup yet, on the Codes and Vault tabs. It takes
/// no room under [nudgeAt] of them, and dismissing it on one tab puts it away on both.
class BackupNudge extends ConsumerWidget {
  const BackupNudge({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(vaultControllerProvider.select((state) => state.accounts));
    final services = ref.watch(vaultControllerProvider.select((state) => state.backupServices));
    final backedUpUntil = ref.watch(
      prefsProvider.select((prefs) => math.max(prefs.lastBackupAt ?? 0, prefs.backupNudgeDismissedAt ?? 0)),
    );
    final count = entriesSince(accounts, services, backedUpUntil == 0 ? null : backedUpUntil);
    if (count < nudgeAt) return const SizedBox.shrink();
    final p = context.palette;
    final b = context.bmc;
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        margin: const EdgeInsets.only(top: 16),
        padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
        decoration: BoxDecoration(
          color: b.warnSoft,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: p.divider),
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_upload_outlined, color: p.warning),
            const SizedBox(width: 12),
            Expanded(
              child: Text(context.t('accounts.backupNudge', {'count': count}), style: AppType.body2.copyWith(color: p.text)),
            ),
            const SizedBox(width: 12),
            FilledButton(
              onPressed: () => unawaited(showExportSheet(context)),
              style: smallButtonStyle,
              child: Text(context.t('settings.health.backUp')),
            ),
            const SizedBox(width: 4),
            IconButton(
              onPressed: () {
                final now = ref.read(clockProvider)().millisecondsSinceEpoch;
                ref.read(prefsProvider.notifier).update((prefs) => prefs.copyWith(backupNudgeDismissedAt: now));
              },
              tooltip: context.t('accounts.backupNudge.dismiss'),
              color: p.textSecondary,
              icon: const Icon(Icons.close_rounded, size: 20),
            ),
          ],
        ),
      ),
    );
  }
}

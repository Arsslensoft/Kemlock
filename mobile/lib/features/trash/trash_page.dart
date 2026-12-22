/// The Trash, opened from the Vault tab: every item the person deleted in the last 30 days, with its kind, the day it was deleted
/// and the day it goes for good (kemlock-core's `docs/trash.md`). A row opens a sheet that restores the item or deletes it for
/// good; Empty Trash deletes all of them. Restoring asks nothing; deleting for good, and emptying, ask first, as deleting always did.
///
/// The page lists names and dates only: nothing secret about an item is shown from the Trash.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:kemlock_core/models/item_history.dart' show versionsOf;
import 'package:kemlock_core/vault/trash.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell_page.dart';
import '../../core/providers.dart';
import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../history/item_history_section.dart';
import '../spaces/hidden_passwords.dart';
import '../sync/sync_sheet_frame.dart';

/// The icon of each kind of item in the Trash.
IconData trashIcon(TrashKind kind) => switch (kind) {
  TrashKind.login => Icons.password_rounded,
  TrashKind.card => Icons.credit_card_rounded,
  TrashKind.identity => Icons.badge_outlined,
  TrashKind.key => Icons.key_rounded,
  TrashKind.note => Icons.sticky_note_2_outlined,
  TrashKind.file => Icons.insert_drive_file_outlined,
  TrashKind.passkey => Icons.fingerprint_rounded,
  TrashKind.code => Icons.timer_outlined,
};

/// The id of the words naming a kind of item in the Trash.
String trashKindId(TrashKind kind) => 'trash.kind.${kind.name}';

/// [time] (epoch ms) as a date, in the phone's language and zone.
String trashDate(BuildContext context, int time) =>
    DateFormat.yMMMd(Localizations.localeOf(context).toLanguageTag()).format(DateTime.fromMillisecondsSinceEpoch(time).toLocal());

/// The tag of a row warns from this many days down.
const trashWarnDays = 3;

/// What is left of an item's 30 days: "12 days left", "1 day left", or that it goes today.
String trashDaysLeft(BuildContext context, int days) => switch (days) {
  <= 0 => context.t('trash.row.today'),
  1 => context.t('trash.row.day'),
  _ => context.t('trash.row.days', {'days': days}),
};

/// The Trash page.
class TrashPage extends ConsumerWidget {
  const TrashPage({super.key});

  Future<void> _empty(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      icon: const Icon(Icons.delete_forever_outlined),
      title: context.t('trash.empty.title'),
      body: Text(context.t('trash.empty.body')),
      confirmLabel: context.t('trash.empty.confirm'),
      cancelLabel: context.t('changePw.cancel'),
    );
    if (!confirmed || !context.mounted) return;
    await ref.read(vaultControllerProvider.notifier).emptyTrash();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final entries = ref.watch(vaultControllerProvider.select((state) => state.trash.entries));
    final access = ref.watch(hiddenPasswordsProvider);
    final now = ref.watch(clockProvider)().millisecondsSinceEpoch;
    return Scaffold(
      backgroundColor: p.background,
      body: StatusBarScrim(
        child: ListView(
          padding: ShellPage.padding(context),
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: IconButton(
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                icon: const Icon(Icons.arrow_back_rounded),
                onPressed: () => context.go('/vault'),
              ),
            ),
            PageTitle(title: context.t('trash.title'), subtitle: context.t('trash.subtitle')),
            const SizedBox(height: 16),
            if (entries.isEmpty)
              EmptyState(
                icon: const Icon(Icons.delete_outline_rounded),
                title: context.t('trash.empty.state.title'),
                body: context.t('trash.empty.state.body'),
              )
            else ...[
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  key: const ValueKey('trash-empty'),
                  style: OutlinedButton.styleFrom(foregroundColor: p.error),
                  onPressed: () => unawaited(_empty(context, ref)),
                  icon: const Icon(Icons.delete_forever_outlined),
                  label: Text(context.t('trash.empty.action')),
                ),
              ),
              const SizedBox(height: 16),
              Group(
                children: [
                  for (final (i, entry) in entries.indexed)
                    _TrashRow(
                      key: ValueKey('trash:${entry.id}'),
                      entry: entry,
                      now: now,
                      first: i == 0,
                      onTap: () => unawaited(showTrashEntrySheet(context, entry, canChange: access.canEdit(entry.entry))),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _TrashRow extends StatelessWidget {
  const _TrashRow({super.key, required this.entry, required this.now, required this.first, required this.onTap});

  final TrashEntry entry;
  final int now;
  final bool first;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final days = entry.daysLeft(now);
    return GroupRow(
      first: first,
      icon: Icon(trashIcon(entry.kind)),
      primary: entry.name.trim().isEmpty ? context.t('trash.untitled') : entry.name,
      secondary: [
        '${context.t(trashKindId(entry.kind))} · ${context.t('trash.row.deleted', {'date': trashDate(context, entry.trashedAt)})}',
        context.t('trash.row.gone', {'date': trashDate(context, entry.purgeAt)}),
        // A conflict version is what a sync set aside: the person may want it before the item goes for good
        if (versionsOf(entry.entry).any((version) => version.conflict)) context.t('trash.row.conflict'),
      ].join('\n'),
      tag: StatusTag(label: trashDaysLeft(context, days), tone: days <= trashWarnDays ? StatusTone.warning : StatusTone.accent),
      onTap: onTap,
    );
  }
}

/// Opens the sheet of [entry]: Restore and Delete forever. With no [canChange], an item of a shared space the person may not
/// change, it only says so.
Future<void> showTrashEntrySheet(BuildContext context, TrashEntry entry, {required bool canChange}) => showAppBottomSheet<void>(
  context,
  label: entry.name.trim().isEmpty ? context.t('trash.untitled') : entry.name,
  builder: (_) => TrashEntrySheet(entry: entry, canChange: canChange),
);

/// What one item in the Trash offers.
class TrashEntrySheet extends ConsumerWidget {
  const TrashEntrySheet({super.key, required this.entry, required this.canChange});

  final TrashEntry entry;
  final bool canChange;

  Future<void> _restore(BuildContext context, WidgetRef ref) async {
    final ok = await ref.read(vaultControllerProvider.notifier).restoreFromTrash([entry.id]);
    if (ok && context.mounted) Navigator.of(context).pop();
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final confirmed = await showConfirmDialog(
      context,
      icon: const Icon(Icons.delete_forever_outlined),
      title: context.t('trash.delete.title'),
      body: Text(context.t('trash.delete.body', {'name': entry.name})),
      confirmLabel: context.t('trash.delete.confirm'),
      cancelLabel: context.t('changePw.cancel'),
    );
    if (!confirmed || !context.mounted) return;
    final ok = await ref.read(vaultControllerProvider.notifier).deleteForever([entry.id]);
    if (ok && context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    return SyncSheetFrame(
      icon: Icon(trashIcon(entry.kind)),
      title: entry.name.trim().isEmpty ? context.t('trash.untitled') : entry.name,
      actions: [
        TextButton(
          style: inheritButtonStyle(context),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.t('trash.sheet.close')),
        ),
      ],
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            StatusTag(label: context.t(trashKindId(entry.kind)), tone: StatusTone.accent),
            Text(
              context.t('trash.row.deleted', {'date': trashDate(context, entry.trashedAt)}),
              style: AppType.caption.copyWith(color: p.textSecondary),
            ),
          ],
        ),
        SheetText(context.t('trash.sheet.gone', {'date': trashDate(context, entry.purgeAt)})),
        if (!canChange) SheetText(context.t('trash.sheet.readOnly')),
        // The earlier versions, and a conflict version above all, can be read before the item is restored or goes for good
        ItemHistorySection(key: const ValueKey('trash-history'), entry: entry.entry),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            TextButton.icon(
              key: const ValueKey('trash-restore'),
              onPressed: canChange ? () => unawaited(_restore(context, ref)) : null,
              icon: const Icon(Icons.restore_from_trash_rounded, size: 20),
              label: Text(context.t('trash.sheet.restore')),
            ),
            TextButton.icon(
              key: const ValueKey('trash-delete'),
              style: TextButton.styleFrom(foregroundColor: p.error),
              onPressed: canChange ? () => unawaited(_delete(context, ref)) : null,
              icon: const Icon(Icons.delete_forever_outlined, size: 20),
              label: Text(context.t('trash.sheet.delete')),
            ),
          ],
        ),
      ],
    );
  }
}

/// The Vault tab's row that opens the Trash, with how many items are in it.
class TrashEntryRow extends ConsumerWidget {
  const TrashEntryRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(vaultControllerProvider.select((state) => state.trashCount));
    return GroupRow(
      first: true,
      icon: const Icon(Icons.delete_outline_rounded),
      primary: context.t('trash.title'),
      secondary: context.t('trash.entry.subtitle'),
      value: count == 0 ? null : Text('$count'),
      onTap: () => context.go('/vault/trash'),
    );
  }
}

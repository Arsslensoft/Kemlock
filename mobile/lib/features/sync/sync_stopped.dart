import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../platform/network.dart';
import '../../ui/ui.dart';
import '../../vault/lock_safe_vault_store.dart';
import '../../vault/vault_controller.dart';
import 'sync.dart';
import 'sync_merge.dart';
import 'sync_sheet.dart' show showSyncSheet;
import 'sync_store.dart';

/// Whether [problem] stays until the person does something about it. A server that can't be reached, or one busy with
/// another device, is tried again by itself.
bool needsPerson(SyncProblem? problem) => switch (problem) {
  null || SyncProblem.network || SyncProblem.server || SyncProblem.conflict => false,
  _ => true,
};

/// Whether something that syncs has stopped on such a problem.
bool syncStopped(SyncSnapshot sync) => sync.status.values.any((status) => needsPerson(status.problem));

/// When what syncs last got through, while its latest try didn't reach the server or was refused by it for now: the time is
/// null when none ever did, and the answer is null while each try got through. Such a problem is tried again by itself, but a
/// certificate this phone doesn't trust looks the same, and lasts.
({int? lastSyncAt})? syncUnreached(SyncSnapshot sync) {
  final failing = sync.status.values.where((s) => s.problem == SyncProblem.network || s.problem == SyncProblem.server);
  if (failing.isEmpty) return null;
  // The list of spaces fails with no time of its own beside the account's entries, which have one
  return (lastSyncAt: failing.map((s) => s.lastSyncAt).nonNulls.maxOrNull);
}

/// Takes the entries of the server space [space] off this phone, and what was kept of syncing it: for a space the
/// account left or was removed from. Everyone still in it keeps what reached it; an entry that never did becomes the
/// person's own. What the scope knew is forgotten and stored before any entry goes, so a run that finds the space again
/// reads none of them as deleted here.
Future<void> removeSpaceFromPhone(WidgetRef ref, String space) async {
  final session = ref.read(vaultControllerProvider).session;
  if (session == null) return;
  final controller = ref.read(vaultControllerProvider.notifier);
  final store = ref.read(syncProvider.notifier);
  // A sync under way still has the entries, so it is dropped: the change is marked first
  controller.markChanged();
  try {
    final sent = await store.sentToSpace(space, session);
    await store.restartScope(space, session);
    if (!controller.stillOpen(session)) return;
    if (sent != null) {
      final ids = scopeLists(ref.read(vaultControllerProvider).lists, space).ids;
      if (!await controller.keepAtHome(space, {
        for (final id in ids)
          if (!sent.contains(id)) id,
      })) {
        return;
      }
      if (!controller.stillOpen(session)) return;
    }
    await controller.applyChange((lists) => applyScope(lists, space, const Lists()));
    if (!controller.stillOpen(session)) return;
    await store.forgetScope(space, session);
  } on SessionWipedError {
    // The vault locked meanwhile: the next sync finds the space again
  }
}

/// Says that a space the account is no longer in left items on this phone, and removes them when asked, or nothing.
class LeftSpacesNotice extends ConsumerWidget {
  const LeftSpacesNotice({super.key});

  Future<void> _remove(BuildContext context, WidgetRef ref) async {
    final sync = ref.read(syncProvider);
    // Files that never went up go with their items: the only copy
    final unsent = sync.leftSpaces.fold(0, (sum, space) => sum + (sync.status[space]?.unsent ?? 0));
    final confirmed = await showConfirmDialog(
      context,
      title: context.t('sync.leftSpace.title'),
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.t('sync.leftSpace.body')),
          if (unsent > 0) Text(context.t('sync.leftSpace.unsentFiles', {'count': unsent})),
        ],
      ),
      confirmLabel: context.t('sync.leftSpace.remove'),
      cancelLabel: context.t('changePw.cancel'),
    );
    if (!confirmed || !context.mounted) return;
    for (final space in ref.read(syncProvider).leftSpaces) {
      await removeSpaceFromPhone(ref, space);
      if (!context.mounted) return;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(syncProvider.select((sync) => sync.leftSpaces.isEmpty))) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: AppAlert(
        severity: AlertSeverity.warning,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('sync.leftSpace')),
            TextButton(
              style: textAlignedButton,
              onPressed: () => unawaited(_remove(context, ref)),
              child: Text(context.t('sync.leftSpace.remove')),
            ),
          ],
        ),
      ),
    );
  }
}

/// Says on a page outside the Sync sheet that sync has stopped, or nothing. New entries stay on this phone meanwhile,
/// and nothing else would show it.
class SyncStoppedNotice extends ConsumerWidget {
  const SyncStoppedNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // While offline mode is on, syncing is paused and says so itself
    if (ref.watch(offlineProvider) || !ref.watch(syncProvider.select(syncStopped))) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: AppAlert(
        severity: AlertSeverity.warning,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('sync.stopped')),
            TextButton(
              style: textAlignedButton,
              onPressed: () => unawaited(showSyncSheet(context)),
              child: Text(context.t('sync.stopped.open')),
            ),
          ],
        ),
      ),
    );
  }
}

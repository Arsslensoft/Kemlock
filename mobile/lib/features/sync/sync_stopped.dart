import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../platform/network.dart';
import '../../ui/ui.dart';
import 'sync.dart';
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
            TextButton(onPressed: () => unawaited(showSyncSheet(context)), child: Text(context.t('sync.stopped.open'))),
          ],
        ),
      ),
    );
  }
}

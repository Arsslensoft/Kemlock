import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import 'sync_store.dart';

/// What a run that found its WebDAV sync file gone asks (`SyncProblem.missing`): wait, and the file is looked for again, or start it
/// again from this device, whose entries then make the new file. [scope] is the vault's own scope or a space's id. The second answer is
/// shown as a destructive one, as "Remove them" is, and asks to be confirmed: the deletions other devices made, which the missing file
/// held, may come back.
class MissingFileChoice extends ConsumerStatefulWidget {
  const MissingFileChoice({super.key, required this.scope, this.enabled = true});

  final String scope;

  /// False while offline mode or a busy sheet holds the run back.
  final bool enabled;

  @override
  ConsumerState<MissingFileChoice> createState() => _MissingFileChoiceState();
}

class _MissingFileChoiceState extends ConsumerState<MissingFileChoice> {
  var _waiting = false;

  Future<void> _restart() async {
    final confirmed = await showConfirmDialog(
      context,
      title: context.t('sync.missing.confirmTitle'),
      body: Text(context.t('sync.missing.confirmBody')),
      confirmLabel: context.t('sync.missing.confirm'),
      cancelLabel: context.t('changePw.cancel'),
    );
    if (!mounted || !confirmed) return;
    ref.read(syncProvider.notifier).decideMissingFile(widget.scope);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final scope = widget.scope;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text(context.t('sync.missing.body'), style: AppType.caption.copyWith(color: p.textSecondary)),
        if (_waiting) Text(context.t('sync.missing.waiting'), key: ValueKey('missing-waiting-$scope'), style: AppType.caption),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            // Waiting is what happens anyway: the next run looks for the file again, which the line says
            if (!_waiting)
              FilledButton.tonal(
                key: ValueKey('missing-wait-$scope'),
                onPressed: widget.enabled ? () => setState(() => _waiting = true) : null,
                child: Text(context.t('sync.missing.wait')),
              ),
            TextButton(
              key: ValueKey('missing-restart-$scope'),
              style: TextButton.styleFrom(foregroundColor: p.error),
              onPressed: widget.enabled ? _restart : null,
              child: Text(context.t('sync.missing.restart')),
            ),
          ],
        ),
      ],
    );
  }
}

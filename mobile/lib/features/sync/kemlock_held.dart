// The items of the vault's own entries that sync holds back (`KmHost.heldItems`): neither a signed list of the vault nor a
// write signature of this account vouches for them, so they are in no list the person sees. Each is kept or deleted here,
// as the held items of a space are in its sheet. Nothing shows while none are held.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import 'kemlock/km_models.dart';
import 'kemlock/km_sync.dart' show KmHeldItem;
import 'sync.dart';
import 'sync_store.dart';

/// The held items of the vault that syncs with [target], in its sync sheet.
class KemlockHeldSection extends ConsumerStatefulWidget {
  const KemlockHeldSection({super.key, required this.target, required this.disabled});

  final KemlockTarget target;

  /// While the sheet is busy or offline: nothing is sent then.
  final bool disabled;

  static ValueKey<String> keepKey(String id) => ValueKey('kemlock-held-keep-$id');

  static ValueKey<String> deleteKey(String id) => ValueKey('kemlock-held-delete-$id');

  @override
  ConsumerState<KemlockHeldSection> createState() => _KemlockHeldSectionState();
}

class _KemlockHeldSectionState extends ConsumerState<KemlockHeldSection> {
  List<KmHeldItem> _held = const [];
  var _failed = false;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final host = ref.read(kemlockHostProvider);
    if (host == null) return;
    try {
      final held = await host.heldItems();
      if (mounted) setState(() => _held = held);
    } catch (_) {
      // The cache can't be read, as when the vault is locking: nothing is offered
    }
  }

  Future<void> _release(KmHeldItem item, {required bool keep}) async {
    final host = ref.read(kemlockHostProvider);
    if (host == null) return;
    if (!keep) {
      final confirmed = await showConfirmDialog(
        context,
        title: context.t('space.held.delete'),
        body: Text(context.t('kemlock.held.deleteConfirm')),
        confirmLabel: context.t('space.held.delete'),
        cancelLabel: context.t('changePw.cancel'),
      );
      if (!confirmed || !mounted) return;
    }
    final lastSyncAt = ref.read(syncProvider).status[kemlockScope]?.lastSyncAt;
    final store = ref.read(syncProvider.notifier);
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      if (keep) {
        await host.keepHeld(widget.target, item.id, lastSyncAt: lastSyncAt);
      } else {
        await host.deleteHeld(widget.target, item.id, lastSyncAt: lastSyncAt);
      }
      // The next run merges what was kept, or removes this phone's copy of what was deleted
      store.requestSync();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
    await _read();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    // A run may hold an item, or take one in
    ref.listen(syncProvider.select((state) => state.status[kemlockScope]), (_, _) => unawaited(_read()));
    final running = ref.watch(syncProvider.select((state) => state.running));
    final disabled = _busy || widget.disabled || running;
    if (_held.isEmpty && !_failed) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        Text(
          context.t('space.held.title'),
          style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
        ),
        Text(context.t('kemlock.held.body'), style: AppType.caption.copyWith(color: p.textSecondary)),
        if (_failed) AppAlert(severity: AlertSeverity.error, child: Text(context.t('kemlock.held.failed'))),
        for (final item in _held) ...[
          Text(context.t('space.held.item', {'named': item.name == null ? 'no' : 'yes', 'name': item.name ?? ''})),
          if (!item.canKeep) Text(context.t('space.held.cantKeep'), style: AppType.caption.copyWith(color: p.textSecondary)),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            overflowSpacing: 8,
            children: [
              TextButton(
                key: KemlockHeldSection.deleteKey(item.id),
                onPressed: disabled ? null : () => unawaited(_release(item, keep: false)),
                child: Text(context.t('space.held.delete')),
              ),
              FilledButton(
                key: KemlockHeldSection.keepKey(item.id),
                onPressed: disabled || !item.canKeep ? null : () => unawaited(_release(item, keep: true)),
                child: Text(context.t('space.held.keep')),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

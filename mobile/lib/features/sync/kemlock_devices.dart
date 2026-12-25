/// The account's devices, adapted from the design canvas's Devices sheet
/// (add-kemlock-server-sync, task 9.4): each device's name and its last use,
/// or "never"; this phone marked; any other device signed out from the list,
/// or all of them at once; and this phone's trust removed. Over them, the
/// sign-in requests that wait, each opened again in the approval sheet.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import 'kemlock/km_api.dart';
import 'kemlock/km_approvals.dart';
import 'kemlock/km_auth_api.dart';
import 'kemlock/km_models.dart';
import 'kemlock/km_trust.dart';
import 'kemlock_approval.dart';
import 'kemlock_flow.dart';
import 'kemlock_setup.dart' show kemlockProblemText;
import 'sync_messages.dart';
import 'sync_sheet_frame.dart';
import 'sync_store.dart';

/// Shows the devices of [target]'s account.
Future<void> showKemlockDevices(BuildContext context) =>
    showAppBottomSheet<void>(context, label: context.t('kemlock.devices.title'), builder: (context) => const KemlockDevicesSheet());

/// The list, with the actions on it.
class KemlockDevicesSheet extends ConsumerStatefulWidget {
  const KemlockDevicesSheet({super.key});

  @override
  ConsumerState<KemlockDevicesSheet> createState() => _KemlockDevicesSheetState();
}

class _KemlockDevicesSheetState extends ConsumerState<KemlockDevicesSheet> {
  List<KmDevice>? _devices;
  Object? _error;
  String? _notice;
  var _busy = false;
  var _opening = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // One asked since the last sync is listed too
    unawaited(ref.read(kemlockApprovalsProvider.notifier).refresh());
  }

  /// Shows the request [id] in the sheet it first showed in, read again so that one answered or expired since isn't
  /// offered. Opening it changes nothing on the server.
  Future<void> _openRequest(String id) async {
    if (_opening) return;
    _opening = true;
    try {
      await ref.read(kemlockApprovalsProvider.notifier).refresh();
      if (!mounted) return;
      final pending = ref.read(kemlockApprovalsProvider).where((pending) => pending.request.id == id).firstOrNull;
      if (pending == null) return;
      await showKemlockApproval(context, pending);
      // A device that was approved is in the list now
      if (mounted) await _load();
    } finally {
      _opening = false;
    }
  }

  Widget _request(KmPendingApproval pending) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 2,
    children: [
      Text(
        context.t('kemlock.approval.title', {'device': pending.request.deviceName}),
        style: AppType.body1.copyWith(color: context.palette.text, fontWeight: FontWeight.w600),
      ),
      SheetText(context.t('kemlock.approval.age', {'minutes': pending.age.inMinutes})),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton(
          key: ValueKey('request-${pending.request.id}'),
          onPressed: _busy ? null : () => _openRequest(pending.request.id),
          child: Text(context.t('kemlock.devices.request.open')),
        ),
      ),
    ],
  );

  KemlockTarget? get _target => ref.read(syncProvider).settings?.kemlock;

  /// Runs [action] with a connection to the server in use, then reads the list again.
  Future<void> _run(Future<void> Function(KmConnection connection, KmAuthApi auth) action, {String? done}) async {
    final host = ref.read(kemlockHostProvider);
    final target = _target;
    if (host == null || target == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      try {
        await host.withAccount(target, (connection, account) => action(connection, KmAuthApi(connection.api)));
        if (done != null && mounted) _notice = done;
      } catch (e) {
        if (mounted) setState(() => _error = e);
      }
      // Read again whatever happened: the step may have gone through in part
      await host.withAccount(target, (connection, account) async {
        final devices = await connection.call((token) => KmAuthApi(connection.api).devices(connection.server, token));
        if (mounted) setState(() => _devices = devices);
      });
    } catch (e) {
      if (mounted) setState(() => _error ??= e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _load() => _run((connection, auth) async {});

  /// Signs [id] out. A device that is already gone is signed out.
  static Future<void> _end(KmConnection connection, KmAuthApi auth, String id) async {
    try {
      await connection.call((token) => auth.signOutDevice(connection.server, token, id));
    } on KmError catch (e) {
      if (e.status != 404) rethrow;
    }
  }

  Future<bool> _confirm(String title, String body) => showConfirmDialog(
    context,
    title: title,
    body: Text(body),
    confirmLabel: context.t('kemlock.devices.confirm'),
    cancelLabel: context.t('changePw.cancel'),
  );

  Future<void> _signOut(KmDevice device) async {
    final sure = await _confirm(
      context.t('kemlock.devices.confirm.one', {'name': device.name}),
      context.t('kemlock.devices.confirm.oneBody'),
    );
    if (!sure || !mounted) return;
    await _run((connection, auth) => _end(connection, auth, device.id));
  }

  Future<void> _signOutOthers() async {
    final sure = await _confirm(context.t('kemlock.devices.confirm.others'), context.t('kemlock.devices.confirm.othersBody'));
    if (!sure || !mounted) return;
    await _endOthers();
  }

  Future<void> _endOthers() => _run((connection, auth) async {
    // The list as it is now: a device that signed in since the sheet opened goes too
    final devices = await connection.call((token) => auth.devices(connection.server, token));
    Object? failed;
    for (final device in devices) {
      if (device.current) continue;
      try {
        await _end(connection, auth, device.id);
      } catch (e) {
        // One that fails leaves the others to be signed out all the same
        failed ??= e;
      }
    }
    if (failed != null) throw failed;
  });

  Future<void> _removeTrust() {
    final target = _target;
    final vaultId = ref.read(vaultControllerProvider).vault.id;
    final trust = ref.read(kemlockTrustProvider);
    final done = context.t('kemlock.devices.trustRemoved');
    return _run((connection, auth) async {
      if (target == null) return;
      // The hardware key goes first, so no copy can open again, then the copy on the server
      await connection.call(
        (token) =>
            trust.removeTrust(api: connection.api, server: connection.server, token: token, tag: kmTrustTag(vaultId, target.accountId)),
      );
    }, done: done);
  }

  String _when(DateTime? at) => at == null ? context.t('kemlock.devices.never') : syncTime(context, at.millisecondsSinceEpoch);

  Widget _device(KmDevice device) {
    final p = context.palette;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Row(
        spacing: 8,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(
                    device.name,
                    style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
                  ),
                  SheetText(context.t('kemlock.devices.lastSeen', {'when': _when(device.lastSeen)})),
                  if (device.trusted) Text(context.t('kemlock.devices.trusted'), style: AppType.caption.copyWith(color: p.textSecondary)),
                ],
              ),
            ),
          ),
          if (device.current)
            Text(context.t('kemlock.devices.thisPhone'), style: AppType.caption.copyWith(color: context.bmc.accentText))
          else
            TextButton(
              style: TextButton.styleFrom(foregroundColor: p.error, padding: const EdgeInsetsDirectional.only(start: 8)),
              onPressed: _busy ? null : () => _signOut(device),
              child: Text(context.t('kemlock.devices.signOut')),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final devices = _devices;
    final mine = devices?.where((device) => device.current).firstOrNull;
    final others = devices?.where((device) => !device.current).length ?? 0;
    return PopScope(
      canPop: !_busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.devices_rounded),
        title: context.t('kemlock.devices.title'),
        actions: [FilledButton(onPressed: _busy ? null : () => Navigator.of(context).pop(), child: Text(context.t('export.close')))],
        children: [
          SheetText(context.t('kemlock.devices.body')),
          for (final pending in ref.watch(kemlockApprovalsProvider)) _request(pending),
          if (_error != null)
            AppAlert(
              severity: AlertSeverity.error,
              child: Text(devices == null ? context.t('kemlock.devices.failed') : kemlockProblemText(context, _error!)),
            ),
          if (_notice case final notice?) AppAlert(severity: AlertSeverity.info, child: Text(notice)),
          if (_busy && devices == null) const LinearProgressIndicator(),
          if (devices != null && devices.isNotEmpty)
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, device) in devices.indexed) ...[if (index > 0) const Divider(height: 1), _device(device)],
              ],
            ),
          if (others > 0)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                style: TextButton.styleFrom(foregroundColor: p.error),
                onPressed: _busy ? null : _signOutOthers,
                child: Text(context.t('kemlock.devices.signOutOthers')),
              ),
            ),
          if (mine != null && mine.trusted)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(onPressed: _busy ? null : _removeTrust, child: Text(context.t('kemlock.devices.removeTrust'))),
            ),
          if (_busy && devices != null) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}

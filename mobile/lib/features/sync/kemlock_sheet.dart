import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/clock_text.dart';
import '../../core/providers.dart' show clockProvider;
import '../../i18n/messages.dart';
import '../../platform/network.dart';
import '../../platform/push.dart' show pushTokensProvider;
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import '../settings/offline_alert.dart';
import '../spaces/km_server_spaces.dart' show kmSpaceCacheKey;
import '../spaces/server_spaces.dart' show spaceCacheForRestored;
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import 'account/account_emergency_access.dart';
import 'account/account_sheet.dart';
import 'account/kemlock_secret_keys.dart';
import 'certificate_trust.dart';
import 'kemlock/km_api.dart';
import 'kemlock/km_cache.dart' show KmCache, kmSentKey;
import 'kemlock/km_failover.dart';
import 'kemlock/km_host.dart' show kmCacheStore;
import 'kemlock/km_models.dart';
import 'kemlock/km_session.dart';
import 'kemlock_devices.dart';
import 'kemlock_held.dart';
import 'kemlock_matching_section.dart';
import 'kemlock_move.dart';
import 'kemlock_move_section.dart';
import 'kemlock_push.dart' show stopPushOfLastAccount;
import 'kemlock_push_switch.dart';
import 'kemlock_resume.dart';
import 'kemlock_setup.dart';
import 'removal_guard.dart';
import 'sync.dart';
import 'sync_messages.dart';
import 'sync_sheet_frame.dart';
import 'sync_stopped.dart';
import 'sync_store.dart';

/// The sheet of a vault that syncs its own entries with Klavidor Server:
/// the account and the server in use, how the last sync went, "Sync now",
/// what a run that would remove many entries asks, the push switch and
/// "Turn off". Settings › Sync shows it in place of the setup once the
/// settings hold a Klavidor Server target.
///
/// "Turn off" signs this phone out on the server, deletes the session, the
/// account's keys and the cache, and removes the target; the vault's
/// entries stay. The trusted-device copy on the server and the hardware key
/// stay until the person removes trust, so turning sync back on with SSO
/// opens the account without an approval.
class KemlockOn extends ConsumerStatefulWidget {
  const KemlockOn({super.key, required this.target, required this.onClose});

  final KemlockTarget target;
  final VoidCallback onClose;

  @override
  ConsumerState<KemlockOn> createState() => _KemlockOnState();
}

class _KemlockOnState extends ConsumerState<KemlockOn> {
  var _busy = false;

  /// The sign-in sheet takes this one's place, after the session ended.
  var _signingIn = false;

  KemlockTarget get _target => widget.target;

  Future<void> _turnOff() async {
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return;
    final controller = ref.read(vaultControllerProvider.notifier);
    final confirmed = await showConfirmDialog(
      context,
      title: context.t('sync.off.title'),
      body: Text(context.t('sync.off.kemlockBody', {'host': kmHost(_target.home.url)})),
      confirmLabel: context.t('sync.off.confirm'),
      cancelLabel: context.t('changePw.cancel'),
    );
    // Locked while the question was open: what is removed below would be whichever vault is open now
    if (!confirmed || !mounted || !controller.stillOpen(session)) return;
    final vault = ref.read(vaultStoreProvider);
    final store = ref.read(syncProvider.notifier);
    final move = ref.read(kemlockMoveProvider.notifier);
    final vaults = ref.read(vaultRegistryProvider);
    final push = ref.read(pushTokensProvider);
    setState(() => _busy = true);
    try {
      // The server can't be reached: the phone signs out anyway, and the device stays listed there until it is removed
      await ref.read(kemlockSignOutProvider)(_target).catchError((Object _) {});
      // Locked meanwhile: what is removed below would be whichever vault is open now
      if (!controller.stillOpen(session)) return;
      // The Secret Keys go with the account's keys; the downgrade pins stay
      for (final key in [keyKemlockSession, keyKemlockAccount, keyKemlockCache, kmSentKey(keyKemlockCache), keyKemlockSecretKeys]) {
        vault.removeEncryptedValue(key);
      }
      await store.saveSettings((store.snapshot.settings ?? noSync).copyWith(kemlock: null), session);
      unawaited(stopPushOfLastAccount(vaults, push));
      // An unfinished move goes with the sign-in, or the vault's own entries would wait for it for ever
      move.forget();
      await store.forgetScope(kemlockScope, session);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// The person knows the server was put back from a backup: what it serves now is taken as the base for each of
  /// [scopes], and what this phone holds that is newer is sent to it again.
  Future<void> _acceptRestored(List<String> scopes) async {
    final host = ref.read(kemlockHostProvider);
    final store = ref.read(syncProvider.notifier);
    if (host == null) return;
    final confirmed = await showConfirmDialog(
      context,
      title: context.t('kemlock.restored.title'),
      body: Text(context.t('kemlock.restored.body')),
      confirmLabel: context.t('kemlock.restored.confirm'),
      cancelLabel: context.t('changePw.cancel'),
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      for (final scope in scopes) {
        if (scope == kemlockScope) {
          await host.acceptRestored();
        } else if (serverSpaceUuidOrNull(scope) case final uuid?) {
          // A space's cache is the app's to change. What it saw deleted stays, or the backup's copies would come back to
          // every member; the scope's state stays as it is
          final key = kmSpaceCacheKey(uuid);
          final stored = await host.values.load(key);
          if (stored != null) {
            final now = ref.read(clockProvider)().millisecondsSinceEpoch;
            await kmCacheStore(host.values, key).write(spaceCacheForRestored(KmCache.fromJson(stored), now: now));
          }
        }
      }
    } on Object {
      // The next run stops again and offers this again
    } finally {
      store.requestSync();
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final sync = ref.watch(syncProvider);
    final status = sync.status[kemlockScope];
    final offline = ref.watch(offlineProvider);
    final problem = status?.problem;
    final away = ref.watch(kemlockAwayProvider);
    final waiting = ref.watch(emergencyWaitingProvider).value ?? 0;
    final unsent = sync.status.values.fold(0, (sum, status) => sum + status.unsent);
    // Stopped because the server gave back less than this phone saw, the vault's own entries or a space's. A list of a
    // space signed by a former editor is not that: taking the server's copy would drop what this phone holds of it
    final older = [
      for (final MapEntry(:key, :value) in sync.status.entries)
        if (value.problem == SyncProblem.kemlockOlder && !value.formerSigner) key,
    ];
    // A space that stopped, which the status above, the vault's own, doesn't say
    final space = sync.status.entries.where((e) => e.key != kemlockScope && needsPerson(e.value.problem)).map((e) => e.value).firstOrNull;
    if (_signingIn) {
      return KemlockSetup(
        resume: _target,
        onClose: widget.onClose,
        onResumed: () {
          if (!mounted) return;
          setState(() => _signingIn = false);
          ref.read(syncProvider.notifier).requestSync();
        },
      );
    }
    return PopScope(
      canPop: !_busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.cloud_sync_outlined),
        title: context.t('sync.title'),
        leading: TextButton(
          style: TextButton.styleFrom(foregroundColor: p.error),
          onPressed: _busy ? null : _turnOff,
          child: Text(context.t('sync.off')),
        ),
        actions: [
          TextButton.icon(
            onPressed: sync.running || _busy || offline ? null : ref.read(syncProvider.notifier).requestSync,
            icon: const Icon(Icons.sync_rounded, size: 20),
            label: Text(context.t('sync.now')),
          ),
          FilledButton(onPressed: _busy ? null : widget.onClose, child: Text(context.t('export.close'))),
        ],
        children: [
          SheetText(context.t('kemlock.on.body', {'host': kmHost(_target.home.url), 'email': _target.email})),
          // Paused, not failed: the last sync's time and result stay shown under it
          if (offline) OfflineAlert(context.t('sync.offline')),
          if (away != null) _away(context, away),
          Semantics(
            liveRegion: true,
            child: AppAlert(
              severity: problem != null ? AlertSeverity.error : AlertSeverity.success,
              child: Text(statusText(context, status)),
            ),
          ),
          for (final server in _target.servers)
            TrustedCertificate(
              key: ValueKey('trusted-${server.url}'),
              url: server.url,
              pin: server.pin,
              onTakenBack: ref.read(syncProvider.notifier).requestSync,
            ),
          // A certificate that changed stops every request to that server, and sends the phone to a replica; they go on
          // only once the person has compared the new one
          if ((problem == SyncProblem.network || away != null) && !offline)
            for (final server in _target.servers)
              CertificateTrust(
                key: ValueKey('certificate-${server.url}'),
                url: server.url,
                pin: server.pin,
                onTrusted: ref.read(syncProvider.notifier).requestSync,
              ),
          if (needsSignIn(problem))
            FilledButton.icon(
              key: const ValueKey('kemlock-sign-in-again'),
              onPressed: _busy || offline ? null : () => setState(() => _signingIn = true),
              icon: const Icon(Icons.login_rounded, size: 20),
              label: Text(context.t('kemlock.on.signInAgain')),
            ),
          if (sync.running) LinearProgressIndicator(semanticsLabel: context.t('sync.running')),
          if (problem == null && (status?.count ?? 0) > 0)
            Text(context.t('kemlock.on.left', {'count': status!.count}), style: AppType.caption.copyWith(color: p.textSecondary)),
          if (space != null && space.problem != problem) AppAlert(severity: AlertSeverity.warning, child: Text(statusText(context, space))),
          if (unsent > 0) AppAlert(severity: AlertSeverity.warning, child: Text(context.t('sync.unsent', {'count': unsent}))),
          if (older.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                key: const ValueKey('kemlock-restored'),
                style: textAlignedButton,
                onPressed: _busy || offline || sync.running ? null : () => unawaited(_acceptRestored(older)),
                icon: const Icon(Icons.restore_rounded, size: 20),
                label: Text(context.t('kemlock.restored.choose')),
              ),
            ),
          if (problem == SyncProblem.removals) ..._removals(context, status?.count ?? 0),
          KemlockHeldSection(target: _target, disabled: _busy || offline),
          const KemlockMoveSection(),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              style: textAlignedButton,
              onPressed: _busy || offline ? null : () => unawaited(showKemlockDevices(context)),
              icon: const Icon(Icons.devices_rounded, size: 20),
              label: Text(context.t('kemlock.devices.open')),
            ),
          ),
          if (waiting > 0)
            AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.emergency.waitingNotice', {'count': waiting}))),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('kemlock-account-open'),
              style: textAlignedButton,
              onPressed: _busy || offline ? null : () => unawaited(showKemlockAccount(context)),
              icon: const Icon(Icons.manage_accounts_rounded, size: 20),
              label: Text(context.t('kemlock.acct.open')),
            ),
          ),
          KemlockPushSwitch(target: _target, disabled: _busy),
          KemlockMatchingSection(target: _target),
          Text(context.t('kemlock.on.hint'), style: AppType.caption.copyWith(color: p.textSecondary)),
        ],
      ),
    );
  }

  /// What a run the removal guard stopped asks, and the two answers.
  List<Widget> _removals(BuildContext context, int count) {
    final store = ref.read(syncProvider.notifier);
    return [
      SheetText(context.t('sync.removals.body', {'count': count})),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          FilledButton.tonal(onPressed: () => store.decideRemovals(RemovalChoice.keep), child: Text(context.t('sync.removals.keep'))),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: context.palette.error),
            onPressed: () => store.decideRemovals(RemovalChoice.remove),
            child: Text(context.t('sync.removals.remove')),
          ),
        ],
      ),
    ];
  }
}

/// The name a replica is shown by: the one its server list gives it, else its host.
String kemlockServerName(KemlockServer server) => server.extra['name'] is String ? server.extra['name']! as String : kmHost(server.url);

/// "Home server offline since 09:12", "Using VPS (Germany)": the vault's home is away and the phone syncs with a
/// replica. Items keep syncing; changes only the home may accept wait for it.
Widget _away(BuildContext context, KmAway away) {
  final time = clockTime(context, away.since);
  return AppAlert(
    severity: AlertSeverity.warning,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text(context.t('kemlock.failover.homeAway', {'time': time})),
        Text(context.t('kemlock.failover.using', {'server': kemlockServerName(away.using)})),
        Text(context.t('kemlock.away.hint')),
      ],
    ),
  );
}

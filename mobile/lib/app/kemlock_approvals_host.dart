import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart' show clockProvider;
import '../features/sync/kemlock_approval.dart';
import '../features/sync/kemlock_push.dart';
import '../features/sync/sync.dart';
import '../features/sync/sync_store.dart';
import '../platform/push.dart';
import '../platform/reminders.dart';
import '../vault/vault_controller.dart';
import 'app_closed_lock.dart' show appShownProvider;

/// Root-level push-nudge and approval-notification bridge that stays alive across
/// vault lock/unlock transitions (outside the unlocked `ShellRoute`), so an
/// `approval` push nudge arriving while the vault is locked still raises the
/// fixed-text notification. Also listened to by [KemlockApprovalsHost] so tests
/// mounting `SyncHost` without `KemlockApp` get the same single subscription.
class _KemlockPushBridge {
  _KemlockPushBridge(this._ref) {
    // Whenever the vault opens, the notice goes: the request is about to be shown. It may be one the Android plugin
    // raised in an earlier process, so what this bridge raised itself is not enough to go by
    _ref.listen(vaultControllerProvider.select((state) => state.session), (_, session) {
      if (session != null) {
        unawaited(_clearNotice());
      }
    }, fireImmediately: true);
    _front = AppLifecycleListener(
      onResume: () {
        if (!_disposed && _ref.read(vaultControllerProvider).session != null) unawaited(_clearNotice());
      },
    );
    final push = _ref.read(pushTokensProvider);
    _nudges = push.onMessage.listen(_nudged);
    _tokenChanges = push.onTokenChanged.listen((_) => unawaited(_tokenChanged()));
    _taps = _ref.read(approvalNoticeProvider).taps.listen((_) => _noticeTapped());
  }

  final Ref _ref;
  late final StreamSubscription<PushMessage> _nudges;
  late final StreamSubscription<void> _tokenChanges;
  late final StreamSubscription<void> _taps;

  /// Klavidor coming back to the front with the vault open shows the request, so the notice goes.
  late final AppLifecycleListener _front;
  var _disposed = false;

  /// The fixed-text notice was tapped while the app runs: the unlock comes first if the vault is locked, and the
  /// host reading the requests when it starts shows the request after it. With the vault open, read them now.
  void _noticeTapped() {
    if (_disposed || _ref.read(vaultControllerProvider).session == null) {
      return;
    }
    unawaited(_clearNotice());
    unawaited(_ref.read(kemlockApprovalsProvider.notifier).refresh());
  }

  /// Raises the notification that a device asks to sign in, with its fixed text. A phone that can't show it
  /// (no permission, no notifications) shows nothing: the request is read at the next open. The notice goes when the
  /// request does, at [until]; one that is over by now raises none.
  Future<void> _raiseNotice(DateTime? until) async {
    final left = until?.difference(_ref.read(clockProvider)());
    if (left != null && left <= Duration.zero) return;
    try {
      final notice = _ref.read(approvalNoticeProvider);
      await (left == null ? notice.show() : notice.show(standsFor: left));
    } on Object {
      // Nothing to show with; the request waits for the next open
    }
  }

  /// Takes the notice back, once the vault is open and the request is read.
  Future<void> _clearNotice() async {
    try {
      await _ref.read(approvalNoticeProvider).clear();
    } on Object {
      // A notice that can't be cleared is cleared by the person
    }
  }

  /// What another device's nudge asks for, which carries only its type. Nothing is fetched while the vault is
  /// locked or Klavidor Server sync is off, or the person turned the push switch off: the nudge is dropped, and
  /// the next open syncs anyway. A locked vault's `approval` nudge raises the fixed-text notification, which names
  /// no one: tapping it opens the unlock, and the request shows once the vault is open. So does one that finds the vault
  /// open with Klavidor behind another app or the phone's lock screen, where nobody sees the request it reads.
  void _nudged(PushMessage message) {
    if (_disposed) {
      return;
    }
    final (:nudge, :until) = message;
    final vault = _ref.read(vaultControllerProvider);
    if (vault.session == null) {
      if (vault.phase == VaultPhase.locked && nudge == PushNudge.approval) {
        unawaited(_raiseNotice(until));
      }
      return;
    }
    final target = _ref.read(syncProvider).settings?.kemlock;
    if (target == null || !target.push) {
      return;
    }
    switch (nudge) {
      case PushNudge.sync:
        _ref.read(syncProvider.notifier).requestSync(changed: true);
      case PushNudge.approval:
        if (!_ref.read(appShownProvider)()) unawaited(_raiseNotice(until));
        // The server sends no sync beside it
        _ref.read(syncProvider.notifier).requestSync();
        unawaited(_ref.read(kemlockApprovalsProvider.notifier).refresh());
    }
  }

  /// The phone's push token changed (a new UnifiedPush endpoint) or went (the distributor ended the registration, or was
  /// uninstalled). A new one is sent to the server at once, by a sync run, which registers a token it doesn't hold; a lost one is
  /// taken back from the server, which would otherwise keep pushing to an address that no longer reaches this phone. Nothing
  /// is done while the vault is locked, Klavidor Server sync is off or the person turned the push switch off: the next open
  /// syncs anyway, and registers the token it finds.
  Future<void> _tokenChanged() async {
    if (_disposed || _ref.read(vaultControllerProvider).session == null) {
      return;
    }
    final target = _ref.read(syncProvider).settings?.kemlock;
    if (target == null || !target.push) {
      return;
    }
    final token = await _ref.read(pushTokensProvider).pushToken();
    if (_disposed) {
      return;
    }
    if (token != null) {
      _ref.read(syncProvider.notifier).requestSync();
      return;
    }
    try {
      await _ref.read(kemlockPushOffProvider)(target);
    } on Object {
      // The server can't be reached: it drops an address that no longer answers on its own
    }
  }

  void dispose() {
    _disposed = true;
    _front.dispose();
    unawaited(_nudges.cancel());
    unawaited(_tokenChanges.cancel());
    unawaited(_taps.cancel());
  }
}

/// Keeps the push-nudge and locked-vault approval-notice listener active from
/// the root of the app, even while the vault is locked and `ShellRoute` is
/// unmounted.
final kemlockPushBridgeProvider = Provider<void>((ref) {
  final bridge = _KemlockPushBridge(ref);
  ref.onDispose(bridge.dispose);
});

/// Reads the sign-in requests other devices of the account have made, while the vault is open: when the
/// Klavidor Server host starts and after each sync (which a nudge also runs), and shows each new one in the
/// approval sheet over the current screen (add-kemlock-server-sync, design 11). A request is shown once; one
/// the person dismissed is not shown again, but stays listed for the next read.
class KemlockApprovalsHost extends ConsumerStatefulWidget {
  const KemlockApprovalsHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<KemlockApprovalsHost> createState() => _KemlockApprovalsHostState();
}

class _KemlockApprovalsHostState extends ConsumerState<KemlockApprovalsHost> {
  final _shown = <String>{};
  var _open = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(kemlockPushBridgeProvider, (_, _) {});
    ref.listenManual(kemlockHostProvider, (_, host) {
      if (host != null) {
        unawaited(ref.read(kemlockApprovalsProvider.notifier).refresh());
      }
    }, fireImmediately: true);
    ref.listenManual(syncProvider.select((sync) => sync.status[kemlockScope]?.lastSyncAt), (previous, at) {
      if (at != null && at != previous) unawaited(ref.read(kemlockApprovalsProvider.notifier).refresh());
    });
    ref.listenManual(kemlockApprovalsProvider, (_, pending) => _showNext());
  }

  void _showNext() {
    if (_open) return;
    final next = ref.read(kemlockApprovalsProvider).where((pending) => !_shown.contains(pending.request.id)).firstOrNull;
    if (next == null) return;
    _shown.add(next.request.id);
    _open = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (mounted) await showKemlockApproval(context, next);
      _open = false;
      if (mounted) _showNext();
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

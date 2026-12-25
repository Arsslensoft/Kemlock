import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../features/sync/kemlock/km_failover.dart' show failoverFailures;
import '../features/sync/kemlock/km_host.dart';
import '../features/sync/kemlock/km_live.dart';
import '../features/sync/kemlock/km_models.dart';
import '../features/sync/kemlock_approval.dart';
import '../features/sync/kemlock_nonces.dart';
import '../features/sync/sync.dart' show SyncProblem, kemlockScope;
import '../features/sync/sync_store.dart';
import '../platform/network.dart';
import '../platform/pinned_http.dart' show CertificatePins;

/// Keeps Klavidor Server's live socket, `/kem/v1/live`, open while the app is in front with the vault unlocked and
/// Klavidor Server sync on (add-kemlock-server-sync, design 13). The server's `sync` frame runs the scheduler as a
/// push nudge does, and its `approval` frame reads the requests. Hiding the app, locking the vault, turning sync
/// off or turning offline mode on closes the socket; showing, unlocking or turning offline mode off opens it
/// again, with the back-off of [KmLive] after a failure. Each time it opens a sync runs, for what changed meanwhile, and
/// one runs when it can't be opened, which moves the phone to the vault's next server when the one in use is down. The
/// five-minute schedule is the floor under it.
class KemlockLiveHost extends ConsumerStatefulWidget {
  const KemlockLiveHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<KemlockLiveHost> createState() => _KemlockLiveHostState();
}

class _KemlockLiveHostState extends ConsumerState<KemlockLiveHost> {
  late final AppLifecycleListener _lifecycle;
  var _front = true;
  KmLive? _live;
  KmHost? _liveHost;
  String? _liveHome;
  String? _liveDevice;
  late final CertificatePins _pins;

  /// The attempts that failed since the socket was last open.
  var _lost = 0;

  @override
  void initState() {
    super.initState();
    _pins = ref.read(certificatePinsProvider)..listen(_takenBack);
    final state = WidgetsBinding.instance.lifecycleState;
    _front = state == null || state == AppLifecycleState.resumed;
    _lifecycle = AppLifecycleListener(
      onShow: () {
        _front = true;
        _update();
      },
      // A host built while a system prompt still covered the app, as after a fingerprint unlock, is never shown:
      // it only resumes
      onResume: () {
        _front = true;
        _update();
      },
      onHide: () {
        _front = false;
        _update();
      },
    );
    ref.listenManual(kemlockHostProvider, (_, _) => _update());
    // The device too: signing in again makes another, and the socket doesn't sit out the back-off its dead one earned
    ref.listenManual(
      syncProvider.select((sync) => (sync.settings?.kemlock?.home.url, sync.settings?.kemlock?.deviceId)),
      (_, _) => _update(),
    );
    ref.listenManual(offlineProvider, (_, _) => _update());
    // A sync reached the server again: the socket doesn't wait out what it backed off by while there was no network
    ref.listenManual(syncProvider.select((sync) => sync.status[kemlockScope]?.problem), (before, now) {
      if (before == SyncProblem.network && now == null && _lost > 0) _restart();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _update());
  }

  /// Opens the socket when everything is in place and none is open, and closes it when something is not.
  void _update() {
    if (!mounted) {
      return;
    }
    final host = ref.read(kemlockHostProvider);
    final target = ref.read(syncProvider).settings?.kemlock;
    final live = _live;
    final moved = target != null && (target.home.url != _liveHome || target.deviceId != _liveDevice);
    if (live != null && (!_front || host == null || target == null || !identical(host, _liveHost) || moved)) {
      _live = null;
      // A host that was retired is held no longer
      _liveHost = null;
      unawaited(live.stop());
    }
    if (_front && host != null && target != null && _live == null && !ref.read(offlineProvider)) {
      _liveHost = host;
      _liveHome = target.home.url;
      _liveDevice = target.deviceId;
      _live = KmLive(
        upgrade: () => _noticing(host.liveUpgrade(_currentTarget(target))),
        connect: (url, {headers = const {}, pin}) async {
          final socket = await _noticing(
            connectWithServerNonce(
              ref.read(liveSocketConnectorProvider),
              url,
              headers: headers,
              // The certificate trusted on this phone since, in place of the saved target's
              pin: ref.read(certificatePinsProvider).trustedFor(url, pin),
              resign: () => host.liveUpgrade(_currentTarget(target)),
            ),
          );
          _lost = 0;
          // Whatever changed while no socket was open
          if (mounted) ref.read(syncProvider.notifier).requestSync();
          return socket;
        },
        onFrame: _frame,
        clock: ref.read(clockProvider),
      )..start();
    }
  }

  /// Waits for one step of an attempt. The second attempt in a row that fails asks for one sync: only a sync finds out
  /// that the server is down and moves to the vault's next one, where the attempts after it then go.
  Future<T> _noticing<T>(Future<T> step) async {
    try {
      return await step;
    } on Object {
      if (++_lost == failoverFailures && mounted) ref.read(syncProvider.notifier).requestSync();
      rethrow;
    }
  }

  /// A certificate was taken back: the socket may rest on it, so it is closed and opened anew.
  void _takenBack(String _) => _restart();

  void _restart() {
    final live = _live;
    if (live == null) return;
    _live = null;
    _liveHost = null;
    unawaited(live.stop());
    _update();
  }

  /// The target as it is now, for an attempt made after the settings changed.
  KemlockTarget _currentTarget(KemlockTarget fallback) => ref.read(syncProvider).settings?.kemlock ?? fallback;

  void _frame(KmLiveFrame frame) {
    if (!mounted) {
      return;
    }
    switch (frame) {
      case KmLiveFrame.sync:
        // What the spaces were read as a moment ago may be what changed
        _liveHost?.reads?.forget();
        ref.read(syncProvider.notifier).requestSync(changed: true);
      case KmLiveFrame.approval:
        unawaited(ref.read(kemlockApprovalsProvider.notifier).refresh());
    }
  }

  @override
  void dispose() {
    _pins.unlisten(_takenBack);
    final live = _live;
    _live = null;
    if (live != null) {
      unawaited(live.stop());
    }
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

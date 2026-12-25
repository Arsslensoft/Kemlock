// The live socket of Klavidor Server opens while the app is in front, also when the host was built under a system prompt.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/app/kemlock_live_host.dart';
import 'package:kemlock/features/sync/kemlock/km_host.dart';
import 'package:kemlock/features/sync/kemlock/km_live.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:material_ui/material_ui.dart';

import '../features/sync/sync_screen_kit.dart';

const _target = KemlockTarget(
  accountId: '00000000-0000-4000-8000-000000000001',
  email: 'me@example.com',
  servers: [KemlockServer(url: 'https://kem.example.com')],
  deviceId: '00000000-0000-4000-8000-0000000000d1',
);

/// Counts the upgrades asked for, and never answers one.
class _Host extends Fake implements KmHost {
  var asked = 0;

  @override
  Future<KmLiveUpgrade> liveUpgrade(KemlockTarget target) {
    asked++;
    return Completer<KmLiveUpgrade>().future;
  }
}

/// Answers every upgrade, so what happens next is up to the connector.
class _ReadyHost extends Fake implements KmHost {
  @override
  Future<KmLiveUpgrade> liveUpgrade(KemlockTarget target) async =>
      KmLiveUpgrade(url: Uri.parse('wss://kem.example.com/kem/v1/live'), headers: const {});
}

void main() {
  testWidgets('opens the socket on a resume that follows no show', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => const KemlockLiveHost(child: SizedBox()),
      ),
    );
    await kit.save(const SyncSettings(kemlock: _target));
    final host = _Host();
    kit.container.read(kemlockHostProvider.notifier).set(host);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);

    await kit.open(tester);
    expect(host.asked, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(host.asked, 1);
  });

  testWidgets('signing in again opens a new socket at once', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => const KemlockLiveHost(child: SizedBox()),
      ),
    );
    await kit.save(const SyncSettings(kemlock: _target));
    final host = _Host();
    kit.container.read(kemlockHostProvider.notifier).set(host);
    await kit.open(tester);
    expect(host.asked, 1);

    await kit.save(SyncSettings(kemlock: _target.copyWith(deviceId: '00000000-0000-4000-8000-0000000000d2')));
    await tester.pumpAndSettle();

    expect(host.asked, 2);
  });

  testWidgets('a sync runs once the server can not be reached, and again when the socket opens', (tester) async {
    final kit = SyncSheetKit()..live.refuse = true;
    await kit.pump(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => const KemlockLiveHost(child: SizedBox()),
      ),
    );
    await kit.save(const SyncSettings(kemlock: _target));
    var asked = 0;
    kit.container.read(syncProvider.notifier).onSyncRequest(({changed = false}) => asked++);
    kit.container.read(kemlockHostProvider.notifier).set(_ReadyHost());
    await kit.open(tester);
    expect(asked, 0, reason: 'one failure may be nothing');

    await tester.pump(KmLive.firstDelay);
    await tester.pumpAndSettle();
    expect(asked, 1, reason: 'the second in a row lets a sync find the next server');

    await tester.pump(KmLive.firstDelay * 2);
    await tester.pumpAndSettle();
    expect(asked, 1, reason: 'once for each outage');

    kit.live.refuse = false;
    await tester.pump(KmLive.firstDelay * 4);
    await tester.pumpAndSettle();
    expect(asked, 2, reason: 'what changed while no socket was open');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a sync that reaches the server again opens the socket at once, whatever it backed off by', (tester) async {
    final kit = SyncSheetKit()..live.refuse = true;
    await kit.pump(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => const KemlockLiveHost(child: SizedBox()),
      ),
    );
    await kit.save(const SyncSettings(kemlock: _target));
    final sync = kit.container.read(syncProvider.notifier);
    var asked = 0;
    sync.onSyncRequest(({changed = false}) => asked++);
    kit.container.read(kemlockHostProvider.notifier).set(_ReadyHost());
    await kit.open(tester);
    for (var i = 0; i < 5; i++) {
      await tester.pump(KmLive.firstDelay * (1 << i));
      await tester.pumpAndSettle();
    }
    sync.setScopeStatus(kemlockScope, const ScopeStatus(problem: SyncProblem.network));
    await tester.pumpAndSettle();
    asked = 0;

    kit.live.refuse = false;
    sync.setScopeStatus(kemlockScope, const ScopeStatus(lastSyncAt: 1));
    await tester.pumpAndSettle();
    expect(asked, 1, reason: 'the socket opened, and a sync follows');
    await tester.pumpWidget(const SizedBox());
  });
}

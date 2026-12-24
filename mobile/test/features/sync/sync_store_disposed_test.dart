import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/sync_store.dart';

import '../../helpers/test_app.dart';

// The sync scheduler is stopped a moment after the screens are (`SyncHost.dispose`), so it can report to a store whose scope is gone
void main() {
  test('the sync store takes a late report from a scheduler without touching its disposed state', () {
    final container = ProviderContainer(overrides: testOverrides());
    final store = container.read(syncProvider.notifier);
    container.dispose();

    expect(() => store.setRunning(false), returnsNormally);
    expect(() => store.setRunning(true), returnsNormally);
    expect(() => store.setScopeStatus('personal', const ScopeStatus(lastSyncAt: 1)), returnsNormally);
    expect(store.unload, returnsNormally);
    expect(() => store.snapshot, returnsNormally);
    expect(store.snapshot.running, isFalse);
  });

  test('so do the Klavidor Server holders the scheduler clears', () {
    final container = ProviderContainer(overrides: testOverrides());
    final away = container.read(kemlockAwayProvider.notifier);
    final host = container.read(kemlockHostProvider.notifier);
    container.dispose();

    expect(() => away.set(null), returnsNormally);
    expect(() => host.set(null), returnsNormally);
  });
}

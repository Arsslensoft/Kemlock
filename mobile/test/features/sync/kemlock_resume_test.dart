// "Sign in again" after the session ended: which problems offer it, and what stays of the settings.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock/km_models.dart';
import 'package:kemlock/features/sync/kemlock_resume.dart';
import 'package:kemlock/features/sync/sync.dart';

KemlockTarget _target({String account = 'a', String device = 'd1', String url = 'https://kem.example', bool push = true}) => KemlockTarget(
  accountId: account,
  email: 'me@example.org',
  servers: [KemlockServer(url: url, role: KemlockServer.home)],
  deviceId: device,
  push: push,
);

void main() {
  test('a session that is over offers a new sign-in, another problem does not', () {
    for (final problem in [SyncProblem.sessionEnded, SyncProblem.sessionReused]) {
      expect(needsSignIn(problem), isTrue);
    }
    expect(needsSignIn(SyncProblem.network), isFalse);
    expect(needsSignIn(null), isFalse);
  });

  test('the same account keeps its settings and takes the new device', () {
    final resumed = resumedTarget(_target(push: false), _target(device: 'd2'))!;

    expect(resumed.deviceId, 'd2');
    expect(resumed.push, isFalse);
    expect(resumed.home.url, 'https://kem.example');
  });

  test('another account, or another server, starts over', () {
    expect(resumedTarget(_target(), _target(account: 'b')), isNull);
    expect(resumedTarget(_target(), _target(url: 'https://other.example')), isNull);
  });
}

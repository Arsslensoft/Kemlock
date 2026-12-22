import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/report_strength.dart';
import 'package:kemlock_core/features/reports/report_engine.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/models/health_ignore.dart';

import '../../helpers/test_app.dart';

const _strong = 'vG7#qLm2!xPz9wRt4&hKd';

void main() {
  const dismissed = {FindingKind.weak: HealthIgnoreEntry(at: 100)};
  const input = ReportInput(
    now: 1000 * 24 * 60 * 60 * 1000,
    logins: [
      ReportLogin(id: 'a', name: 'Mail', username: 'sam', password: 'password1', domains: ['example.com'], addedAt: 1),
      ReportLogin(id: 'b', name: 'Bank', password: 'password1', addedAt: 1, pinned: true),
      ReportLogin(id: 'c', name: 'Shop', password: _strong, previousPasswords: ['password1'], addedAt: 1),
      ReportLogin(id: 'd', name: 'Forum', password: 'qwerty', healthIgnore: dismissed, addedAt: 1),
      ReportLogin(id: 'e', name: 'Blog', password: _strong, healthIgnore: dismissed, addedAt: 1),
      ReportLogin(id: 'f', name: 'Hidden', password: 'letmein', hiddenPassword: true, addedAt: 1),
      ReportLogin(id: 'g', name: 'Empty', addedAt: 1),
      // Weak only because of what it is called
      ReportLogin(id: 'h', name: 'Zorblatquux', password: 'zorblatquux', addedAt: 1),
    ],
    pwned: {'password1': 3},
  );

  test('a report from the cached strengths is the report the engine makes', () {
    final held = StrengthSession();
    for (final login in held.missing(input)) {
      held.estimate(login, testStrengthData);
    }
    final made = held.reportOf(input, testStrengthData);
    final expected = report(input, strength: testStrengthData);

    expect(made.findings.map((finding) => finding.toJson()).toList(), expected.findings.map((finding) => finding.toJson()).toList());
    expect(made.counts, expected.counts);
    expect(made.dismissed, expected.dismissed);
    expect(made.score, expected.score);
  });

  test('each password is estimated once, and again after the session is cleared', () {
    final held = StrengthSession();
    final first = held.missing(input);
    for (final login in first) {
      held.estimate(login, testStrengthData);
    }

    expect(first.map((login) => login.id), isNot(contains('f')));
    expect(held.missing(input), isEmpty);
    held.clear();
    expect(held.missing(input), hasLength(first.length));
  });
}

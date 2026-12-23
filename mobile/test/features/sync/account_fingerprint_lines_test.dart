// The emergency contact's digits, as both people read them: groups of five, four to a line.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/account/account_emergency_access.dart';

void main() {
  test('digits already in groups keep their groups', () {
    final groups = [for (var i = 0; i < 12; i++) '${10000 + i}'];
    final expected = [groups.sublist(0, 4).join(' '), groups.sublist(4, 8).join(' '), groups.sublist(8).join(' ')];

    expect(fingerprintLines(groups.join(' ')), expected);
    expect(fingerprintLines(groups.join()), expected);
  });
}

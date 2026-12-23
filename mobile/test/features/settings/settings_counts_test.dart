// What Settings counts and says at the top: the shared spaces, server ones included, and the health card's line.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/settings/settings_page.dart';
import 'package:kemlock/features/settings/vault_health_card.dart';

void main() {
  test('a space on Kemlock Server counts, once however it is known', () {
    const server = '0190b3a0-0000-7000-8000-000000000001';

    expect(sharedSpaceCount(synced: ['personal', 'kemlock', server]), 1);
    expect(sharedSpaceCount(synced: [server], member: [server]), 1);
    expect(sharedSpaceCount(), 0);
  });

  test('"one step left" is said only when one is', () {
    expect(vaultHealthLevel(5, 7), 2);
    expect(vaultHealthLevel(4, 6), 2);
    expect(vaultHealthLevel(5, 6), 3);
    expect(vaultHealthLevel(7, 8), 3);
    expect(vaultHealthLevel(6, 6), 4);
    expect(vaultHealthLevel(2, 5), 2);
  });
}

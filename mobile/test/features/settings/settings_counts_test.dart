// The line the health card says at the top of Settings.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/settings/vault_health_card.dart';

void main() {
  test('"one step left" is said only when one is', () {
    expect(vaultHealthLevel(5, 7), 2);
    expect(vaultHealthLevel(4, 6), 2);
    expect(vaultHealthLevel(5, 6), 3);
    expect(vaultHealthLevel(7, 8), 3);
    expect(vaultHealthLevel(6, 6), 4);
    expect(vaultHealthLevel(2, 5), 2);
  });
}

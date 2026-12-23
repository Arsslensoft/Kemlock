// What a new PGP key accepts as its address.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/keys/generate_key_sheet.dart';

void main() {
  test('takes an address and refuses what is none', () {
    expect(isKeyAddress('me@example.org'), isTrue);
    expect(isKeyAddress('me@localhost'), isTrue);
    for (final text in ['not-an-email', '@example.org', 'me@', 'a b@example.org', 'Me <me@example.org>']) {
      expect(isKeyAddress(text), isFalse, reason: text);
    }
  });
}

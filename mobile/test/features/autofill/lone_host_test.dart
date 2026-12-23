import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/autofill/autofill_copy.dart';
import 'package:kemlock/features/logins/login_sites.dart';
import 'package:kemlock/models/login.dart';

void main() {
  test('a login on a lone host is filled on that host alone', () {
    for (final host in ['nas', 'localhost', '[::1]']) {
      final domains = loginDomains(Login(id: 'l', name: 'Home', websites: [host], addedAt: 0));

      expect(domains, ['=$host']);
      expect(hostMatches(host, domains.single), isTrue);
      expect(hostMatches('www.$host', domains.single), isFalse);
      expect(hostMatches('evil.$host', domains.single), isFalse);
    }
  });

  test('an account keeps a lone website for itself, and takes no one-word issuer for a host', () {
    expect(autofillDomains('Larkspur', websites: ['nas', '[fd00::1]']), ['=nas', '=[fd00::1]']);
  });
}

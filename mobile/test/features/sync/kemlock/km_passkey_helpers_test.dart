// What a Klavidor Server security-key or passkey sign-in claims about itself: the origin a browser would report for the
// server's address, the names the server may ask a key about, and the client data an assertion signs.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock/km_passkey.dart';

import '../../../helpers/test_app.dart' show bundledSuffixes;

void main() {
  group('the origin', () {
    String origin(String address) => kmPasskeyOrigin(Uri.parse(address));

    test('is the scheme and host, with the port when it is not 443', () {
      expect(origin('https://vault.example.org'), 'https://vault.example.org');
      expect(origin('https://vault.example.org:443'), 'https://vault.example.org');
      expect(origin('https://vault.example.org:8443'), 'https://vault.example.org:8443');
    });

    test('leaves a path out and writes the host in lower case', () {
      expect(origin('https://example.org/vault/'), 'https://example.org');
      expect(origin('https://example.org:8443/vault'), 'https://example.org:8443');
      expect(origin('https://Vault.Example.ORG'), 'https://vault.example.org');
    });

    test('keeps an IPv6 host in its brackets', () {
      expect(origin('https://[2001:db8::1]:8443'), 'https://[2001:db8::1]:8443');
    });
  });

  group('the rpId rule', () {
    bool allowed(String rpId, String address) => kmPasskeyRpIdAllowed(rpId, Uri.parse(address), suffixes: bundledSuffixes);

    test('takes the host itself, in any case', () {
      expect(allowed('vault.example.org', 'https://vault.example.org'), isTrue);
      expect(allowed('vault.example.org', 'https://vault.example.org:8443/vault'), isTrue);
      expect(allowed('Vault.Example.org', 'https://VAULT.example.org'), isTrue);
      expect(allowed('localhost', 'https://localhost:18443'), isTrue);
    });

    test('takes a parent domain', () {
      expect(allowed('example.org', 'https://vault.example.org'), isTrue);
      expect(allowed('example.org', 'https://a.b.example.org'), isTrue);
    });

    test('refuses a bare top-level name', () {
      expect(allowed('org', 'https://vault.example.org'), isFalse);
      expect(allowed('', 'https://vault.example.org'), isFalse);
    });

    test('refuses a public suffix, under which anyone can register a name', () {
      expect(allowed('co.uk', 'https://vault.example.co.uk'), isFalse);
      expect(allowed('example.co.uk', 'https://vault.example.co.uk'), isTrue);
      expect(allowed('herokuapp.com', 'https://vault-alice.herokuapp.com'), isFalse);
      expect(allowed('github.io', 'https://vault.alice.github.io'), isFalse);
      expect(allowed('alice.github.io', 'https://vault.alice.github.io'), isTrue);
    });

    test('without the Public Suffix List, takes the host only', () {
      bool bare(String rpId, String address) => kmPasskeyRpIdAllowed(rpId, Uri.parse(address));

      expect(bare('vault.example.org', 'https://vault.example.org:8443'), isTrue);
      expect(bare('example.org', 'https://vault.example.org'), isFalse);
      expect(bare('co.uk', 'https://vault.example.co.uk'), isFalse);
    });

    test('refuses an unrelated host, and one that only ends the same', () {
      expect(allowed('accounts.example.com', 'https://vault.example.org'), isFalse);
      expect(allowed('ample.org', 'https://vault.example.org'), isFalse);
      expect(allowed('vault.example.org', 'https://example.org'), isFalse);
      expect(allowed('.example.org', 'https://vault.example.org'), isFalse);
    });

    test('gives an IP address no parent domain', () {
      expect(allowed('192.168.1.20', 'https://192.168.1.20'), isTrue);
      expect(allowed('1.20', 'https://192.168.1.20'), isFalse);
      expect(allowed('168.1.20', 'https://192.168.1.20:8443'), isFalse);
      expect(allowed('vault.example.org', 'https://192.168.1.20'), isFalse);
      expect(allowed('2001:db8::1', 'https://[2001:db8::1]'), isTrue);
    });
  });

  group('the client data', () {
    test('is what a browser writes, byte for byte', () {
      final clientData = kmPasskeyClientData(
        challenge: 'x8G1k0ZH-D-N9AZUasBulEHWFpbehFLDT5O2O-L0Qmk',
        origin: kmPasskeyOrigin(Uri.parse('https://localhost:18443')),
      );

      expect(
        utf8.decode(clientData),
        '{"type":"webauthn.get","challenge":"x8G1k0ZH-D-N9AZUasBulEHWFpbehFLDT5O2O-L0Qmk","origin":"https://localhost:18443","crossOrigin":false}',
      );
    });

    test('is hashed with SHA-256', () {
      // The SHA-256 of the three bytes "abc" (FIPS 180-2, appendix B.1)
      expect(
        kmPasskeyClientDataHash(Uint8List.fromList(utf8.encode('abc'))).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join(),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });
  });
}

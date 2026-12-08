import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/crypto/bytes.dart';
import 'package:kemlock/crypto/p256.dart';
import 'package:kemlock/features/autofill/form_inbox.dart';
import 'package:kemlock/features/logins/login_inbox.dart';
import 'package:kemlock/features/passkeys/passkey_inbox.dart';

Map<String, Object?> _json(String path) => jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Uint8List _hex(String hex) => Uint8List.fromList([for (var i = 0; i < hex.length; i += 2) int.parse(hex.substring(i, i + 2), radix: 16)]);

void main() {
  // The inbox key and ephemeral key of the passkey fixture, so the fixtures share them
  final passkeys = _json('test/fixtures/passkeys/passkeys.json')['inbox']! as Map<String, Object?>;
  Future<P256KeyPair> key(String part) async =>
      P256KeyPair.fromPkcs8(unb64((passkeys[part]! as Map<String, Object?>)['privateKey']! as String));

  // Written once by an implementation of the format that isn't this one (Python's cryptography), which also
  // reproduces logins.json; Kotlin reads the same file (FormInboxFixtureTest)
  group('the fixture', () {
    final cases = (_json('test/fixtures/passkeys/forms.json')['cases']! as List<Object?>).cast<Map<String, Object?>>();

    test('has every case', () => expect(cases, hasLength(3)));

    for (final c in cases) {
      test('seals and opens ${c['name']}', () async {
        final inbox = await key('key');
        final ephemeral = await key('ephemeral');
        final record = FormInboxRecord.fromJson(c['record']! as Map<String, Object?>);

        expect(record.toJson(), c['record'], reason: 'the record is written in its fixed order');
        expect(await sealFormRecord(record, inbox.point, ephemeral: ephemeral, nonce: _hex(c['nonce']! as String)), c['file']);
        expect((await openFormRecord(c['file']! as String, inbox)).toJson(), c['record']);
        expect(isFormFile(c['file']! as String), isTrue);
        expect(isLoginFile(c['file']! as String), isFalse);
      });
    }

    test('a version before cards finds no passkey in a card file, and leaves it', () async {
      final inbox = await key('key');
      await expectLater(openInboxRecord(cases.first['file']! as String, inbox), throwsA(isA<InboxFileError>()));
    });
  });

  test('says which kind a file holds', () {
    expect(formFileKind('{"v":1,"kind":"card"}'), 'card');
    expect(formFileKind('{"v":1,"kind":"identity"}'), 'identity');
    expect(formFileKind('{"v":1,"kind":"login"}'), isNull);
    expect(formFileKind('{"v":1}'), isNull);
    expect(formFileKind('not json'), isNull);
    expect(isFormFile(passkeys['file']! as String), isFalse);
  });

  test('another key keeps a form file shut', () async {
    final file = await sealFormRecord(
      const CardInboxRecord(id: 'c', name: 'Card •••• 4242', number: '4242424242424242', at: 1),
      newP256KeyPair().point,
    );
    await expectLater(openFormRecord(file, newP256KeyPair()), throwsA(isA<InboxFileError>()));
  });

  test('a card file does not open as an identity file', () async {
    final inbox = newP256KeyPair();
    final file = jsonDecode(
      await sealFormRecord(const CardInboxRecord(id: 'c', name: 'n', number: '4242424242424242', at: 1), inbox.point),
    ) as Map<String, Object?>;
    // The same bytes under the other kind: the other info derives another key
    await expectLater(openFormRecord(jsonEncode({...file, 'kind': 'identity'}), inbox), throwsA(isA<InboxFileError>()));
  });

  test('refuses what is not a form file of this version', () async {
    final inbox = newP256KeyPair();
    await expectLater(openFormRecord('not json', inbox), throwsA(isA<InboxFileError>()));
    await expectLater(openFormRecord('{"v":2,"kind":"card"}', inbox), throwsA(isA<InboxFileError>()));
    await expectLater(openFormRecord('{"v":1,"kind":"login"}', inbox), throwsA(isA<InboxFileError>()));
  });

  test('a saved card becomes a card AutoFill saved, its number as digits', () {
    final card = const CardInboxRecord(
      id: 'c1',
      name: 'Card •••• 1111',
      cardholder: 'Ada Larkspur',
      number: '4111 1111-1111 1111',
      expMonth: 5,
      expYear: 29,
      code: '737',
      at: 1795300180000,
    ).toCard();

    expect((card.id, card.name, card.cardholder, card.number), ('c1', 'Card •••• 1111', 'Ada Larkspur', '4111111111111111'));
    expect((card.expMonth, card.expYear, card.code), (5, 2029, '737'));
    expect((card.source, card.addedAt), ('autofill', 1795300180000));
  });

  test('a saved identity becomes an identity AutoFill saved', () {
    final record = FormInboxRecord.fromJson({
      'kind': 'identity',
      'id': 'i1',
      'name': 'Ada Larkspur',
      'givenName': 'Ada',
      'familyName': 'Larkspur',
      'email': 'ada@example.org',
      'address': {
        'lines': ['12 rue des Lilas'],
        'city': 'Lyon',
        'country': 'FR',
      },
      'at': 7,
    });
    final identity = (record as IdentityInboxRecord).toIdentity();

    expect((identity.id, identity.fullName, identity.email), ('i1', 'Ada Larkspur', 'ada@example.org'));
    // A record holds its list by identity, so the list is compared on its own
    expect(identity.address!.lines, ['12 rue des Lilas']);
    expect((identity.address!.city, identity.address!.country), ('Lyon', 'FR'));
    expect((identity.source, identity.addedAt), ('autofill', 7));
  });

  test('refuses a record of no kind it knows, or without what it needs', () {
    expect(() => FormInboxRecord.fromJson({'kind': 'login', 'password': 'p'}), throwsFormatException);
    expect(() => FormInboxRecord.fromJson({'kind': 'card', 'id': 'c', 'name': 'n'}), throwsFormatException);
    expect(() => FormInboxRecord.fromJson({'kind': 'identity', 'name': 'n'}), throwsFormatException);
  });

  test('never prints a number or a detail', () {
    const card = CardInboxRecord(id: 'c', name: 'n', number: '4111111111111111', code: '737', at: 1);
    expect('$card', isNot(contains('4111')));
    expect('$card', isNot(contains('737')));
  });
}

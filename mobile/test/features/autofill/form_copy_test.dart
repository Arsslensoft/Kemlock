import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/autofill/autofill_copy.dart';
import 'package:kemlock/models/identity.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/models/payment_card.dart';

typedef Json = Map<String, Object?>;

PaymentCard card({String? number = '4111 1111 1111 1111', int? expYear = 29}) => PaymentCard(
  id: 'c1',
  name: 'Visa',
  cardholder: ' Ada Larkspur ',
  number: number,
  brand: 'Visa',
  expMonth: 5,
  expYear: expYear,
  code: '737',
  pin: '1234',
  validFromMonth: 1,
  validFromYear: 2024,
  note: 'private',
  addedAt: 1,
);

const identity = Identity(
  id: 'i1',
  name: 'Home',
  title: 'Dr',
  givenName: 'Ada',
  familyName: 'Larkspur',
  email: 'ada@example.org',
  phone: ' ',
  birthDate: '1990-12-10',
  address: IdentityAddress(lines: ['12 rue des Lilas'], city: 'Lyon', postalCode: '69003', country: 'FR'),
  documents: [IdentityDocument(id: 'd1', type: 'passport', number: 'X1234567')],
  note: 'private',
  addedAt: 1,
);

void main() {
  group('AutofillCard', () {
    test('hands over what a payment form takes, the number as digits, and never the PIN or a note', () {
      final json = AutofillCard.of(card()).toJson();

      expect(json, {
        'id': 'c1',
        'name': 'Visa',
        'cardholder': 'Ada Larkspur',
        'number': '4111111111111111',
        'brand': 'Visa',
        'expMonth': 5,
        'expYear': 2029,
        'code': '737',
      });
      expect(jsonEncode(json), isNot(contains('1234')));
      expect(jsonEncode(json), isNot(contains('private')));
    });

    test('keeps only its name, brand and last four digits in the index', () {
      final index = AutofillCard.of(card()).toIndexJson();

      expect(index, {'id': 'c1', 'name': 'Visa', 'brand': 'Visa', 'lastFour': '1111'});
      expect(jsonEncode(index), isNot(contains('4111')));
      expect(jsonEncode(index), isNot(contains('737')));
    });

    test('leaves out what a card lacks', () {
      final lacking = AutofillCard.of(card(number: null, expYear: null));
      expect(lacking.toJson().keys, containsAll(['id', 'name']));
      expect(lacking.toJson().containsKey('number'), isFalse);
      expect(lacking.toJson().containsKey('expYear'), isFalse);
      expect(lacking.toIndexJson().containsKey('lastFour'), isFalse);
    });

    test('gives a short number whole as its last digits', () {
      expect(AutofillCard.of(card(number: '123')).lastFour, '123');
    });
  });

  group('AutofillIdentity', () {
    test('hands over names, contact details, birth date and address, never documents or a note', () {
      final json = AutofillIdentity.of(identity).toJson();

      expect(json, {
        'id': 'i1',
        'name': 'Home',
        'title': 'Dr',
        'givenName': 'Ada',
        'familyName': 'Larkspur',
        'email': 'ada@example.org',
        'birthDate': '1990-12-10',
        'address': {
          'lines': ['12 rue des Lilas'],
          'city': 'Lyon',
          'postalCode': '69003',
          'country': 'FR',
        },
      });
      expect(jsonEncode(json), isNot(contains('X1234567')));
      expect(jsonEncode(json), isNot(contains('private')));
    });

    test('keeps only its name in the index', () {
      expect(AutofillIdentity.of(identity).toIndexJson(), {'id': 'i1', 'name': 'Home'});
    });
  });

  group('the copy and the index', () {
    final cards = [AutofillCard.of(card())];
    final identities = [AutofillIdentity.of(identity)];

    test('hold cards and identities only when there are some, as every copy before them', () {
      expect(autofillCopy('v', const []), {'v': 1, 'vault': 'v', 'accounts': <Object?>[]});
      expect(autofillIndex('v', const []), {'v': 1, 'vault': 'v', 'accounts': <Object?>[]});

      final copy = autofillCopy('v', const [], cards: cards, identities: identities);
      expect((copy['cards']! as List<Object?>).single, cards.single.toJson());
      expect((copy['identities']! as List<Object?>).single, identities.single.toJson());
    });

    test('keep a card’s number and an identity’s details out of the index', () {
      final index = jsonEncode(autofillIndex('v', const [], cards: cards, identities: identities));

      expect(index, contains('"lastFour":"1111"'));
      for (final secret in ['4111111111111111', '737', 'ada@example.org', '12 rue des Lilas', '1990-12-10']) {
        expect(index, isNot(contains(secret)), reason: secret);
      }
    });
  });

  group('a login’s linked code', () {
    final entry = autofillEntry(
      OtpAccount(id: 'a1', issuer: 'GitHub', label: 'ada', secret: 'JBSWY3DPEHPK3PXP', addedAt: 0),
    )!;

    test('goes in the copy with its secret, and never in the index', () {
      final login = AutofillLogin(id: 'l1', name: 'GitHub', username: 'ada', password: 'pw', domains: const ['github.com'], totp: entry);

      expect(login.toJson()['totp'], entry.toJson());
      expect((login.toJson()['totp']! as Json)['key'], isNotEmpty);
      expect(login.toIndexJson().containsKey('totp'), isFalse);
      expect(jsonEncode(autofillIndex('v', const [], logins: [login])), isNot(contains('"key"')));
    });

    test('is left out of a login that has none, as a copy before it', () {
      const login = AutofillLogin(id: 'l1', name: 'GitHub', password: 'pw', domains: ['github.com']);
      expect(login.toJson().containsKey('totp'), isFalse);
    });
  });
}

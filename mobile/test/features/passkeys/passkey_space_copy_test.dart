import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/autofill/autofill_copy.dart';
import 'package:kemlock/models/passkey.dart';

// What the phone's passkey providers read of a space's passkeys: the copy holds them with their key, the index without it, and both
// name the space so the provider labels them. Which passkeys go in is the host's choice (`HiddenPasswords.canUsePasskey`).
Passkey _passkey(String id, {String? spaceId}) => Passkey(
  id: id,
  credentialId: 'cred-$id',
  rpId: 'github.com',
  userHandle: 'dXNlcg',
  userName: 'octocat',
  privateKey: 'KEY-$id',
  spaceId: spaceId,
  addedAt: 0,
);

void main() {
  final own = _passkey('p1');
  final shared = _passkey('p2', spaceId: 'space-1');

  test('a passkey of a space carries the space’s id and name, the vault’s own passkey neither', () {
    final copy = autofillCopy('main', const [], passkeys: [own, shared], spaceNames: const {'space-1': 'Family'});
    final passkeys = (copy['passkeys']! as List<Object?>).cast<Map<String, Object?>>();

    expect(passkeys[0].containsKey('spaceId'), isFalse);
    expect(passkeys[0].containsKey('spaceName'), isFalse);
    expect((passkeys[1]['spaceId'], passkeys[1]['spaceName']), ('space-1', 'Family'));
    expect(passkeys[1]['privateKey'], 'KEY-p2');
  });

  test('the index names the space and never holds a key', () {
    final index = autofillIndex('main', const [], passkeys: [shared], spaceNames: const {'space-1': 'Family'});
    final passkey = (index['passkeys']! as List<Object?>).single! as Map<String, Object?>;

    expect((passkey['spaceId'], passkey['spaceName']), ('space-1', 'Family'));
    expect(passkey.containsKey('privateKey'), isFalse);
  });

  test('a space with no name known is written with its id alone, and the sign count is never written', () {
    final passkey = autofillPasskey(shared, withKey: true);

    expect(passkey['spaceId'], 'space-1');
    expect(passkey.containsKey('spaceName'), isFalse);
    expect(passkey.keys.where((key) => key.toLowerCase().contains('count')), isEmpty);
  });

  test('a copy of the vault’s own passkeys reads as it did before spaces', () {
    final copy = autofillCopy('main', const [], passkeys: [own]);

    expect(copy['passkeys'], [autofillPasskey(own, withKey: true)]);
    expect((copy['passkeys']! as List<Object?>).single, isNot(contains('spaceId')));
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kemlock/features/breaches/pwned_passwords.dart';
import 'package:kemlock/platform/network.dart';

import 'leak_kit.dart';

// SHA-1("password") is 5BAA6 1E4C9B93F3F0682250B6CF8331B7EE68FD8
const _prefix = '5BAA6';
const _suffix = '1E4C9B93F3F0682250B6CF8331B7EE68FD8';

/// A Pwned Passwords answer of [lines], and what was asked of it.
class _Service {
  _Service(this.lines, {this.status = 200});

  final List<String> lines;
  final int status;
  final requests = <http.Request>[];

  late final client = MockClient((request) async {
    requests.add(request);
    return http.Response(lines.join('\r\n'), status);
  });

  PwnedPasswords get check => PwnedPasswords(client, userAgent: () async => 'Klavidor/1.1.0');
}

Matcher get _cannotTell => throwsA(isA<LeakCheckError>());

void main() {
  test('asks for the five characters the hash begins with, and for nothing else of it', () async {
    final service = _Service(['0018A45C4D1DEF81644B54AB7F969B88D65:1', '$_suffix:3861493']);

    expect(await service.check.timesLeaked('password'), 3861493);

    final request = service.requests.single;
    expect(request.method, 'GET');
    expect(request.url.toString(), 'https://api.pwnedpasswords.com/range/$_prefix');
    expect(request.body, isEmpty);
    // All of the request but the host, whose name has "password" in it
    final sent = '${request.url.path} ${request.url.query} ${request.headers} ${request.body}'.toUpperCase();
    expect(sent, isNot(contains(_suffix)));
    expect(sent, isNot(contains(_suffix.substring(0, 6))));
    expect(sent, isNot(contains('PASSWORD')));
  });

  test('asks for a padded answer and names the app', () async {
    final service = _Service(const []);

    await service.check.timesLeaked('password');

    expect(service.requests.single.headers['Add-Padding'], 'true');
    expect(service.requests.single.headers['User-Agent'], 'Klavidor/1.1.0');
  });

  test('hashes the password as typed, in UTF-8', () async {
    const password = 'pässwörd ✓ ';
    final hash = sha1.convert(utf8.encode(password)).toString().toUpperCase();
    final service = _Service(['${hash.substring(5)}:7']);

    expect(await service.check.timesLeaked(password), 7);
    expect(service.requests.single.url.path, '/range/${hash.substring(0, 5)}');
  });

  test('finds the suffix in either case, and with space around it', () async {
    expect(await _Service(['${_suffix.toLowerCase()}:12']).check.timesLeaked('password'), 12);
    expect(await _Service([' $_suffix : 12 ']).check.timesLeaked('password'), 12);
  });

  test('a password that is not in the answer has not leaked', () async {
    final service = _Service(['0018A45C4D1DEF81644B54AB7F969B88D65:1', '00D4F6E8FA6EECAD2A3AA415EEC418D38EC:2']);

    expect(await service.check.timesLeaked('password'), 0);
  });

  test('an entry added as padding, with a count of zero, is no match', () async {
    expect(await _Service(['$_suffix:0']).check.timesLeaked('password'), 0);
  });

  test('skips a line it cannot read', () async {
    final service = _Service(['', 'not a line', ':5', '$_suffix:many', '$_suffix:42']);

    expect(await service.check.timesLeaked('password'), 42);
  });

  test('cannot tell when the service answers with an error', () async {
    for (final status in [403, 429, 500, 503]) {
      await expectLater(_Service(['$_suffix:9'], status: status).check.timesLeaked('password'), _cannotTell, reason: '$status');
    }
  });

  test('cannot tell when there is no connection', () async {
    final check = PwnedPasswords(MockClient((_) async => throw http.ClientException('offline')), userAgent: () async => 'Klavidor');

    await expectLater(check.timesLeaked('password'), _cannotTell);
  });

  test('cannot tell when no answer comes in time', () async {
    final never = Completer<http.Response>();
    final check = PwnedPasswords(
      MockClient((_) => never.future),
      userAgent: () async => 'Klavidor',
      timeout: const Duration(milliseconds: 20),
    );

    await expectLater(check.timesLeaked('password'), _cannotTell);
  });

  test('waits ten seconds for the answer unless told otherwise', () {
    expect(
      PwnedPasswords(MockClient((_) async => http.Response('', 200)), userAgent: () async => 'Klavidor').timeout,
      const Duration(seconds: 10),
    );
  });

  test('cannot tell from an answer far larger than a padded one', () async {
    final service = _Service([for (var i = 0; i < 30000; i++) '${i.toRadixString(16).padLeft(35, '0').toUpperCase()}:1', '$_suffix:9']);

    await expectLater(service.check.timesLeaked('password'), _cannotTell);
  });

  test('drops an answer that never ends once it is far larger than a padded one', () async {
    final lines = utf8.encode('0018A45C4D1DEF81644B54AB7F969B88D65:1\r\n' * 1000);
    var sent = 0;
    Stream<List<int>> endless() async* {
      while (true) {
        sent += lines.length;
        yield lines;
      }
    }

    final check = PwnedPasswords(
      MockClient.streaming((request, _) async => http.StreamedResponse(endless(), 200)),
      userAgent: () async => 'Klavidor/1.1.0',
    );

    await expectLater(check.timesLeaked('password'), throwsA(isA<LeakCheckError>().having((e) => e.reason, 'reason', 'answer too large')));
    expect(sent, lessThanOrEqualTo((1 << 20) + 2 * lines.length));
  });

  test('cannot tell when the user agent is not there in time', () async {
    final never = Completer<String>();
    final check = PwnedPasswords(
      MockClient((_) async => http.Response('', 200)),
      userAgent: () => never.future,
      timeout: const Duration(milliseconds: 20),
    );

    await expectLater(check.timesLeaked('password'), _cannotTell);
  });

  test('cannot tell when the user agent cannot be had', () async {
    final check = PwnedPasswords(MockClient((_) async => http.Response('', 200)), userAgent: () async => throw StateError('no version'));

    await expectLater(check.timesLeaked('password'), _cannotTell);
  });

  // openspec: add-offline-mode: the gate under the check, should a screen ask while offline mode is on
  test('cannot tell, and asks nothing, through a gated client while offline mode is on', () async {
    final service = _Service(['$_suffix:3']);
    var offline = true;
    final check = PwnedPasswords(GatedClient(() => service.client, NetworkGate(() => offline)), userAgent: () async => 'Klavidor/1.1.0');

    await expectLater(check.timesLeaked('password'), _cannotTell);
    expect(service.requests, isEmpty);

    offline = false;
    expect(await check.timesLeaked('password'), 3);
  });

  group('the counts of many passwords', () {
    const passwords = ['password', 'letmein', 'qwerty123', 'dragon2019', 'hunter2'];

    PwnedPasswords checkOf(FakePwnedPasswords service) => PwnedPasswords(service.client, userAgent: () async => 'Klavidor/1.1.0');

    test('asks once for each distinct five-character prefix, never for a password twice, and always with padding', () async {
      final service = FakePwnedPasswords(leaked: {'password': 9, 'letmein': 4});

      final answer = await checkOf(service).countsOf([...passwords, 'password', 'letmein', '']);

      expect(answer.counts, {'password': 9, 'letmein': 4});
      expect(answer.failed, isEmpty);
      expect(service.requests, hasLength(passwords.length));
      expect(service.asked.toSet(), {for (final password in passwords) FakePwnedPasswords.prefixOf(password)});
      for (final request in service.requests) {
        expect(request.headers['Add-Padding'], 'true');
        expect(request.url.pathSegments.last, hasLength(5), reason: 'five characters of the SHA-1, never the password');
        expect(request.url.path, isNot(contains('password')));
      }
    });

    test('asks in a shuffled order, not the vault’s', () async {
      final service = FakePwnedPasswords();
      final prefixes = [for (final password in passwords) FakePwnedPasswords.prefixOf(password)];

      await checkOf(service).countsOf(passwords, random: Random(7));

      expect(service.asked, ([...prefixes]..shuffle(Random(7))));
      // Different seeds order the same prefixes differently, so no order is the vault's own
      final other = FakePwnedPasswords();
      await checkOf(other).countsOf(passwords, random: Random(8));
      expect(other.asked, isNot(service.asked));
      expect(other.asked.toSet(), service.asked.toSet());
    });

    test('leaves the passwords of a prefix the service did not answer in failed, and stops after three misses in a row', () async {
      final service = FakePwnedPasswords(leaked: {'password': 9}, down: true);

      final answer = await checkOf(service).countsOf(passwords);

      expect(answer.counts, isEmpty);
      expect(answer.failed, passwords.toSet());
      expect(service.requests, hasLength(3));
    });

    test('asks nothing more once it is no longer allowed, and returns nothing, even of the prefixes that answered', () async {
      var allowed = true;
      // The check is turned off while the first answer comes in
      final answered = <String>[];
      final client = MockClient((request) async {
        answered.add(request.url.pathSegments.last);
        allowed = false;
        return http.Response('${FakePwnedPasswords.hashOf('password').substring(5)}:9', 200);
      });

      final answer = await PwnedPasswords(client, userAgent: () async => 'Klavidor/1.1.0').countsOf(passwords, allowed: () => allowed);

      expect(answered, hasLength(1));
      expect(answer.counts, isEmpty);
      expect(answer.failed, isEmpty);
    });

    test('asks nothing at all when it is not allowed from the start', () async {
      final service = FakePwnedPasswords(leaked: {'password': 9});

      final answer = await checkOf(service).countsOf(passwords, allowed: () => false);

      expect(service.requests, isEmpty);
      expect(answer.counts, isEmpty);
      expect(answer.failed, isEmpty);
    });

    test('joins the request for a prefix that another run has out, and asks again after one that failed', () async {
      final gate = Completer<void>();
      var requests = 0;
      var down = false;
      final client = MockClient((request) async {
        requests++;
        await gate.future;
        if (down) return http.Response('no', 503);
        return http.Response('${FakePwnedPasswords.hashOf('password').substring(5)}:9', 200);
      });
      final check = PwnedPasswords(client, userAgent: () async => 'Klavidor/1.1.0');
      final inFlight = <String, Future<Map<String, int>>>{};

      final first = check.countsOf(['password'], inFlight: inFlight);
      final second = check.countsOf(['password'], inFlight: inFlight);
      await Future<void>.delayed(Duration.zero);
      gate.complete();
      final answers = await Future.wait([first, second]);

      expect(requests, 1);
      expect(
        [for (final answer in answers) answer.counts],
        [
          {'password': 9},
          {'password': 9},
        ],
      );
      expect(inFlight, isEmpty);

      // One that failed is not held on to
      down = true;
      expect((await check.countsOf(['password'], inFlight: inFlight)).failed, {'password'});
      down = false;
      expect((await check.countsOf(['password'], inFlight: inFlight)).counts, {'password': 9});
      expect(requests, 3);
    });

    test('keeps the counts of the prefixes that answered when another did not', () async {
      final flaky = PwnedPasswords(
        MockClient((request) async {
          final prefix = request.url.pathSegments.last;
          if (prefix == FakePwnedPasswords.prefixOf('letmein')) return http.Response('no', 503);
          return http.Response('${FakePwnedPasswords.hashOf('password').substring(5)}:9', 200);
        }),
        userAgent: () async => 'Klavidor/1.1.0',
      );

      final answer = await flaky.countsOf(['password', 'letmein']);

      expect(answer.counts, {'password': 9});
      expect(answer.failed, {'letmein'});
    });
  });
}

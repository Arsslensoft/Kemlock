/// Whether a password is among those known from data breaches, asked of Have I Been
/// Pwned's Pwned Passwords without the password leaving the phone (openspec:
/// password-leak-check).
///
/// The service is asked for every leaked password whose SHA-1 hash starts with the same
/// five characters as this one's, and the answer is searched here. It learns those five
/// characters, 20 of the hash's 160 bits, and nothing else.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../platform/network.dart' show AnswerTooLarge, readAnswer;
import 'hibp.dart';

/// The password couldn't be checked: no answer in time, or one that can't be read. It
/// says nothing about the password either way.
class LeakCheckError implements Exception {
  const LeakCheckError(this.reason);

  final String reason;

  @override
  String toString() => 'LeakCheckError: $reason';
}

/// Asks Pwned Passwords through [client], which tests replace with a `MockClient`.
class PwnedPasswords {
  PwnedPasswords(this.client, {required this.userAgent, this.timeout = const Duration(seconds: 10)});

  final http.Client client;

  /// The `User-Agent`, which the service refuses a request without.
  final Future<String> Function() userAgent;

  /// How long to wait for the answer.
  final Duration timeout;

  static const _rangeUrl = 'https://api.pwnedpasswords.com/range/';

  /// A padded answer is under 40 kB; anything far past that isn't one.
  static const _maxBytes = 1 << 20;

  /// How many times [password] appears in the breaches Pwned Passwords knows, 0 when it
  /// isn't among them. Throws a [LeakCheckError] when it can't tell.
  Future<int> timesLeaked(String password) async {
    // Of the password as typed: the service hashes the UTF-8 bytes of each leaked one
    final hash = _hash(password);
    final suffixes = await _range(hash.substring(0, 5));
    return suffixes[hash.substring(5)] ?? 0;
  }

  /// How many times each of [passwords] that appears in the breaches does, and the passwords the service couldn't answer for. One
  /// request goes out for each distinct five-character prefix, in a shuffled order, so the order of the vault's logins doesn't
  /// show in the order of the requests; each carries the prefix alone. A prefix the service doesn't answer puts its passwords in
  /// `failed`, not in `counts`; after [giveUpAfter] misses in a row nothing more is asked, as the phone is probably offline.
  ///
  /// [allowed] says whether asking is still permitted (the vault still open, the check still on and confirmed): it is read before
  /// each prefix and after each answer, and once it is false nothing more is asked and nothing is returned (no counts, none failed),
  /// as what was found belongs to a question nobody is asking any more.
  ///
  /// [inFlight] holds the requests under way, by prefix: runs that share one (a second run starting while the first still waits,
  /// as when the vault's logins change) join the request already out instead of sending it again. A request leaves it when it ends,
  /// answered or not, so a prefix that failed is asked again by the next run.
  Future<({Map<String, int> counts, Set<String> failed})> countsOf(
    Iterable<String> passwords, {
    Random? random,
    int giveUpAfter = 3,
    bool Function()? allowed,
    Map<String, Future<Map<String, int>>>? inFlight,
  }) async {
    const dropped = (counts: <String, int>{}, failed: <String>{});
    bool stopped() => allowed != null && !allowed();
    final byPrefix = <String, Map<String, List<String>>>{};
    for (final password in passwords.toSet()) {
      if (password.isEmpty) continue;
      final hash = _hash(password);
      ((byPrefix[hash.substring(0, 5)] ??= {})[hash.substring(5)] ??= []).add(password);
    }
    final prefixes = byPrefix.keys.toList()..shuffle(random ?? Random.secure());
    final counts = <String, int>{};
    final failed = <String>{};
    var misses = 0;
    for (final prefix in prefixes) {
      if (stopped()) return dropped;
      final wanted = byPrefix[prefix]!;
      if (misses >= giveUpAfter) {
        failed.addAll(wanted.values.expand((passwords) => passwords));
        continue;
      }
      try {
        final suffixes = await _asked(prefix, inFlight);
        if (stopped()) return dropped;
        misses = 0;
        for (final MapEntry(key: suffix, value: matching) in wanted.entries) {
          final count = suffixes[suffix] ?? 0;
          if (count > 0) {
            for (final password in matching) {
              counts[password] = count;
            }
          }
        }
      } on LeakCheckError {
        if (stopped()) return dropped;
        misses++;
        failed.addAll(wanted.values.expand((passwords) => passwords));
      }
    }
    return stopped() ? dropped : (counts: counts, failed: failed);
  }

  /// [_range] of [prefix], or the request for it that [inFlight] already holds.
  Future<Map<String, int>> _asked(String prefix, Map<String, Future<Map<String, int>>>? inFlight) {
    if (inFlight == null) return _range(prefix);
    final held = inFlight[prefix];
    if (held != null) return held;
    final asking = inFlight[prefix] = _range(prefix);
    unawaited(
      asking.then<void>(
        (_) {
          inFlight.remove(prefix);
        },
        onError: (Object _) {
          inFlight.remove(prefix);
        },
      ),
    );
    return asking;
  }

  static String _hash(String password) => sha1.convert(utf8.encode(password)).toString().toUpperCase();

  /// The padded answer for [prefix]: each suffix of a leaked password's hash with its count. Throws a [LeakCheckError] when the
  /// service doesn't answer in time or answers badly.
  Future<Map<String, int>> _range(String prefix) async {
    Future<http.Response> ask() async {
      final request = http.Request('GET', Uri.parse('$_rangeUrl$prefix'))
        ..headers.addAll({
          'User-Agent': await userAgent(),
          // Pads the answer to 800-1,000 lines, so its size says nothing of the prefix
          'Add-Padding': 'true',
        });
      // Dropped once it passes the limit, not read whole first
      return readAnswer(await client.send(request), _maxBytes);
    }

    final http.Response response;
    try {
      // The wait covers reading the app's version for the user agent too
      response = await ask().timeout(timeout);
    } on TimeoutException {
      throw const LeakCheckError('no answer in time');
    } on AnswerTooLarge {
      throw const LeakCheckError('answer too large');
    } catch (error) {
      throw LeakCheckError('no answer: $error');
    }
    if (response.statusCode != 200) throw LeakCheckError('status ${response.statusCode}');

    // Lines of SUFFIX:COUNT; the padding's have a count of 0
    final suffixes = <String, int>{};
    for (final line in const LineSplitter().convert(response.body)) {
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final count = int.tryParse(line.substring(colon + 1).trim());
      if (count != null && count > 0) suffixes[line.substring(0, colon).trim().toUpperCase()] = count;
    }
    return suffixes;
  }
}

/// The leak check, through the client and user agent every Have I Been Pwned request uses.
final pwnedPasswordsProvider = Provider<PwnedPasswords>(
  (ref) => PwnedPasswords(ref.watch(hibpClientProvider), userAgent: () => ref.read(hibpUserAgentProvider.future)),
);

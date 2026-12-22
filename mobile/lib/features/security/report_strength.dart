// The strength of each password, estimated once per unlocked session and in small chunks, so the reports don't hold the UI
// thread: the estimate is by far the slowest part of core's `report`, which would otherwise run it again for every password on
// every change.
library;

import 'dart:convert';
import 'dart:math' show Random;

import 'package:crypto/crypto.dart';
import 'package:kemlock_core/features/reports/report_engine.dart';
import 'package:kemlock_core/features/reports/report_types.dart';
import 'package:kemlock_core/features/reports/strength/strength.dart';

/// How many passwords are estimated before the event loop gets a turn.
const strengthChunk = 8;

/// The estimates of one vault session, in memory only. They are kept by a digest of the password and of the words the estimate
/// reads with it, keyed with a random key made for the session, so the cache holds no password and nothing to test guesses
/// against once it is gone.
class StrengthSession {
  StrengthSession() : _key = List<int>.generate(32, (_) => Random.secure().nextInt(256));

  final List<int> _key;
  final _results = <String, StrengthResult>{};

  /// The last report made, shown while new passwords are being estimated.
  ReportResult? last;

  bool _estimated(ReportLogin login) => !login.hiddenPassword && (login.password?.isNotEmpty ?? false);

  String _digest(ReportLogin login) =>
      Hmac(sha256, _key).convert(utf8.encode(jsonEncode([login.password, ...reportUserInputs(login)]))).toString();

  /// The logins of [input] to [estimate] before [reportOf] can answer for it, one of each password and words.
  List<ReportLogin> missing(ReportInput input) {
    final seen = <String>{};
    return [
      for (final login in input.logins)
        if (_estimated(login))
          if (_digest(login) case final digest when !_results.containsKey(digest) && seen.add(digest)) login,
    ];
  }

  void estimate(ReportLogin login, StrengthData data) =>
      _results[_digest(login)] = estimateStrength(login.password!, userInputs: reportUserInputs(login), data: data);

  void clear() {
    _results.clear();
    last = null;
  }

  /// What core's `report` says of [input], with the strengths from the cache.
  ReportResult reportOf(ReportInput input, StrengthData data) => report(input, strength: data, known: (login) => _results[_digest(login)]);
}

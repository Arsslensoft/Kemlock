// One renewal of a refresh token on the wire, however many hosts of however many vault openings ask for it at once: a
// server that takes a second use for a stolen session ends it. Keyed by the server's address and the request, which holds
// the token, so it is one account's session on one server.

import 'dart:async';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../platform/network.dart' show readAnswer;
import 'kemlock/km_api.dart' show KmApi;

typedef _Answer = ({int status, Map<String, String> headers, Uint8List body});

class OneRenewalClient extends http.BaseClient {
  OneRenewalClient(this.inner, {this.joinedFor = const Duration(seconds: 25)});

  final http.Client inner;

  /// How long a renewal that isn't answered is joined. Less than a caller waits for it (`KmApi.timeout`), so the retry
  /// that follows one that hangs goes out instead of hanging with it.
  final Duration joinedFor;

  /// The renewals out now. None is kept once answered: the answer holds the session's tokens.
  static final _out = <String, Future<_Answer>>{};

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.Request || !request.url.path.endsWith('/auth/token') || !request.body.contains('"refresh_token"')) {
      return inner.send(request);
    }
    final key = '${request.url}\n${request.body}';
    final answer = await (_out[key] ?? _first(key, request));
    return http.StreamedResponse(
      Stream.value(answer.body),
      answer.status,
      contentLength: answer.body.length,
      headers: answer.headers,
      request: request,
    );
  }

  Future<_Answer> _first(String key, http.Request request) {
    late final Future<_Answer> asked;
    // A block, so that the removed future isn't returned and waited for by itself
    void drop() {
      if (identical(_out[key], asked)) _out.remove(key);
    }

    final stale = Timer(joinedFor, drop);
    asked = _ask(request).whenComplete(() {
      stale.cancel();
      drop();
    });
    return _out[key] = asked;
  }

  /// Read with the limit every answer of the server has: it is held in memory whole.
  Future<_Answer> _ask(http.Request request) async {
    final response = await readAnswer(await inner.send(request), KmApi.maxJsonBytes);
    return (status: response.statusCode, headers: response.headers, body: response.bodyBytes);
  }

  @override
  void close() => inner.close();
}

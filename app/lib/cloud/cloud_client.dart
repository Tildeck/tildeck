import 'dart:async';
import 'dart:convert';
import 'dart:io' show HttpDate, HttpException;

import 'package:http/http.dart' as http;

import '../vault/models.dart';
import 'cloud_machine.dart';

class CloudAnswer {
  const CloudAnswer(this.status, this.body, {this.sentAt});

  final int status;
  final String body;
  final DateTime? sentAt;

  bool get ok => status == 200;

  Map<String, dynamic> get json {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw CloudFailure(CloudProblemKind.unexpected, code: 'HTTP $status');
    }
    return decoded is Map<String, dynamic>
        ? decoded
        : throw CloudFailure(CloudProblemKind.unexpected, code: 'HTTP $status');
  }
}

class CloudClient {
  CloudClient(
    this._http, {
    this.timeout = const Duration(seconds: 30),
    this.waitAfterLimit = const Duration(seconds: 2),
    DateTime Function()? clock,
  }) : _deviceClock = clock ?? DateTime.now;

  final http.Client _http;
  final Duration timeout;
  final Duration waitAfterLimit;
  final DateTime Function() _deviceClock;
  var _clockCorrection = Duration.zero;
  final _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (isCancelled) return;
    _cancelled.complete();
    _http.close();
  }

  void close() => _http.close();

  DateTime get now => _deviceClock().add(_clockCorrection);

  bool correctClock({required DateTime signedAt, required DateTime? serverTime}) {
    const tolerated = Duration(minutes: 1);
    if (serverTime == null || serverTime.difference(signedAt).abs() <= tolerated) return false;
    _clockCorrection = serverTime.difference(_deviceClock());
    return true;
  }

  Future<T> untilCancelled<T>(Future<T> work) {
    if (isCancelled) {
      work.ignore();
      throw const CloudCancelled();
    }
    return Future.any([work, _cancelled.future.then((_) => throw const CloudCancelled())]);
  }

  Future<CloudAnswer> get(String host, String path, {Map<String, String> query = const {}, required String token}) =>
      send('GET', Uri.https(host, path, query.isEmpty ? null : query), headers: {'authorization': 'Bearer $token'});

  Future<CloudAnswer> send(String method, Uri url, {Map<String, String> headers = const {}, String body = ''}) async {
    if (!url.isScheme('https')) throw const CloudFailure(CloudProblemKind.unexpected);
    final request = http.AbortableRequest(method, url, abortTrigger: _cancelled.future)
      ..followRedirects = false
      ..headers.addAll({'accept-encoding': 'identity', ...headers});
    if (body.isNotEmpty) request.bodyBytes = utf8.encode(body);
    try {
      return await untilCancelled(
        _http
            .send(request)
            .then(
              (answer) async => CloudAnswer(
                answer.statusCode,
                utf8.decode(await answer.stream.toBytes()),
                sentAt: _timeIn(answer.headers['date']),
              ),
            )
            .timeout(timeout),
      );
    } on TimeoutException {
      throw const CloudFailure(CloudProblemKind.slow);
    } on FormatException {
      throw const CloudFailure(CloudProblemKind.unexpected);
    } on CloudCancelled {
      rethrow;
    } on Exception {
      if (isCancelled) throw const CloudCancelled();
      throw const CloudFailure(CloudProblemKind.noConnection);
    }
  }
}

DateTime? _timeIn(String? header) {
  if (header == null) return null;
  try {
    return HttpDate.parse(header);
  } on HttpException {
    return null;
  }
}

CloudFailure failureOf(int status, String code) => CloudFailure(switch (status) {
  401 => CloudProblemKind.wrongKey,
  403 => CloudProblemKind.noPermission,
  429 => CloudProblemKind.limit,
  _ => CloudProblemKind.unexpected,
}, code: code.isEmpty ? 'HTTP $status' : code);

void failWhenEndless(int page) {
  const mostPages = 200;
  if (page > mostPages) throw const CloudFailure(CloudProblemKind.unexpected, code: '> $mostPages pages');
}

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_team_server.dart';
import 'test_secrets.dart';

/// The server's account and sync API (server/app/routers/account.py and
/// sync.py), in memory, for tests of the client: exactly-next versions,
/// account revisions, conflicts with the current record, tombstones,
/// paging, and new devices that wait for approval. Kept small on purpose;
/// the server's own behavior is covered by server/tests against PostgreSQL,
/// and this must follow it when that changes.
class FakeSyncServer {
  FakeSyncServer({this.pullLimit = 1000}) {
    tokens.addAll([tokenA, tokenB]);
  }

  int pullLimit;
  int revision = 0;
  final records = <String, Map<String, dynamic>>{};

  /// Two device tokens the server takes from the start, new for each
  /// server.
  final tokenA = testSecret();
  final tokenB = testSecret();

  /// Valid device tokens.
  final tokens = <String>{};

  /// Refuse sync with this error code (403 `email_not_verified`, say).
  String? refuse;

  /// Runs inside a push, before the server answers.
  Future<void> Function()? duringPush;

  bool losesPushAnswers = false;

  int pushes = 0;

  static const longestCiphertext = 1024 * 1024;

  /// Every request's path, in order.
  final paths = <String>[];

  /// Key derivation settings prelogin answers with instead of the account's:
  /// a server asking for weak ones.
  Map<String, dynamic>? preloginKdf;

  /// Two-factor sign-in: when on, requests that prove a key need [totpCode]
  /// too (the one code the fake accepts, every time).
  bool totpEnabled = false;
  String totpCode = testCode();

  final approvalCode = testCode();
  String? shownApprovalCode;

  /// The TOTP secret the server hands out when two-factor sign-in starts.
  final totpSecret = testTotpSecret();

  bool older = false;

  DateTime? eraseAt;
  int deletionDays = 7;

  bool sendsEmail = true;
  int resendsLeft = 5;
  String? pendingEmail;

  bool totpRequired = false;
  bool totpPending = false;
  DateTime? totpDue;

  bool offline = false;
  final losesAnswersOf = <String>{};
  Future<void> Function()? duringAnswer;

  bool dueByServerClock = false;
  bool get _twoFactorBlocks =>
      totpRequired && !totpEnabled && (dueByServerClock || !(totpDue?.isAfter(DateTime.now()) ?? false));

  String version = '0.0.0';
  bool relaysAvailable = false;
  String? refusesRelays;
  final relays = <Map<String, Object?>>[];
  int? notRemovedWith;
  String? lastRelayToken;
  String afterRelayToken = '';

  String accountId = '1f0c2f56-7a55-4d0b-8f35-0a4f5d0c1a11';
  FakeTeamServer? teams;

  http.Response? _relays(String method, String path, Map<String, dynamic> body) {
    if (path == '/api/relay/agents' && method == 'GET') {
      return http.Response(jsonEncode(relays), 200, headers: {'content-type': 'application/json'});
    }
    if (path == '/api/relay/agents' && method == 'POST') {
      if (refusesRelays case final code?) return _error(code == 'relay_too_many_agents' ? 409 : 403, code);
      final agent = {
        'id': 'agent-${relays.length + 1}',
        'name': body['name'],
        'created_at': '2026-12-25T09:00:00Z',
        'last_seen_at': null,
        'online': false,
      };
      relays.add(agent);
      lastRelayToken = '${testSecret()}$afterRelayToken';
      return http.Response(
        jsonEncode({'agent': agent, 'token': lastRelayToken}),
        201,
        headers: {'content-type': 'application/json'},
      );
    }
    if (path.startsWith('/api/relay/agents/') && method == 'DELETE') {
      if (notRemovedWith case final status?) return http.Response('', status);
      final before = relays.length;
      relays.removeWhere((agent) => agent['id'] == path.split('/').last);
      return relays.length == before ? _error(404, 'relay_agent_not_found') : http.Response('', 204);
    }
    return null;
  }

  bool? makesBackups = true;
  final destinations = <Map<String, Object?>>[];
  final backupFiles = <String, String>{};
  final hostKey = (host_key: 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5', fingerprint: 'SHA256:b64fingerprint');
  Map<String, dynamic>? lastDestination;
  String? refusesDestination;

  Map<String, Object?> addDestination(String id, String place, {String? error, bool backedUp = true}) {
    final destination = {
      'id': id,
      'kind': 'sftp',
      'place': place,
      'keep': 30,
      'created_at': '2027-01-01T09:00:00Z',
      'backed_up_at': backedUp ? '2027-01-02T09:00:00Z' : null,
      'error': error,
      'cleaning_failed': false,
    };
    destinations.add(destination);
    return destination;
  }

  http.Response? _backups(String method, String path, Map<String, dynamic> body) {
    if (!path.startsWith('/api/backup/')) return null;
    final makes = makesBackups;
    if (makes == null) return http.Response('{"detail":"Not Found"}', 404);
    if (path == '/api/backup/host-key') {
      return _json({'host_key': hostKey.host_key, 'fingerprint': hostKey.fingerprint});
    }
    final parts = path.split('/');
    if (parts.length == 4) {
      if (method == 'GET') return _json({'enabled': makes, 'destinations': destinations});
      if (_owner(body) case final refused?) return refused;
      if (refusesDestination case final code?) return _error(502, code);
      lastDestination = body;
      return http.Response(
        jsonEncode(addDestination('d${destinations.length + 1}', 'sftp.example.test', backedUp: false)),
        201,
        headers: {'content-type': 'application/json'},
      );
    }
    final destination = destinations.firstWhere((one) => one['id'] == parts[4]);
    if (method == 'DELETE') {
      destinations.remove(destination);
      return http.Response('', 204);
    }
    if (method == 'PATCH') {
      destination['keep'] = body['keep'];
      return http.Response('', 204);
    }
    if (parts.length == 6) {
      return _json([
        for (final MapEntry(key: id, value: text) in backupFiles.entries)
          {'id': id, 'created_at': '2027-01-02T09:00:00Z', 'size': text.length},
      ]);
    }
    return switch (backupFiles[parts.last]) {
      final text? => http.Response(text, 200, headers: {'content-type': 'application/octet-stream'}),
      _ => _error(404, 'backup_file_missing'),
    };
  }

  void expireToken(String deviceId) => tokens.remove(devices[deviceId]!['token']);

  void confirmEmail() {
    account!['email'] = pendingEmail;
    pendingEmail = null;
  }

  static const _newerCalls = {
    '/api/account/recovery-key',
    '/api/account/email',
    '/api/account/delete',
    '/api/account/restore',
    '/api/devices/revoke-others',
  };

  static const _allowedWithoutTwoFactor = {
    '/api/account',
    '/api/account/totp/start',
    '/api/account/totp/confirm',
    '/api/account/totp/disable',
    '/api/account/verify-email/resend',
    '/api/account/delete',
    '/api/devices/revoke-others',
  };

  http.Response? _secondFactor(Map<String, dynamic> body, String wrong) {
    if (!totpEnabled) return null;
    final code = body['totp_code'];
    if (code == null) return _error(401, 'totp_required');
    return code == totpCode ? null : _error(401, wrong);
  }

  /// The one account, once registered: its request body.
  Map<String, dynamic>? account;
  bool emailVerified = true;
  String? registration = 'open';
  final usedInvites = <String>{};

  /// id -> {id, name, status, token, claim}.
  final devices = <String, Map<String, dynamic>>{};

  http.Client get client => MockClient((request) async {
    if (offline) throw http.ClientException('no network');
    final answer = await _handle(request);
    await duringAnswer?.call();
    if (losesAnswersOf.contains(request.url.path)) throw http.ClientException('connection lost');
    return answer;
  });

  Future<http.Response> _handle(http.Request request) async {
    final path = request.url.path;
    paths.add(path);
    if (older && _newerCalls.contains(path)) return http.Response('{"detail":"Method Not Allowed"}', 405);
    if (path == '/api/info') {
      return _json({'name': 'tildeck', 'version': version, 'protocol_version': 1, 'registration': registration});
    }
    if (path == '/api/health/ready') return _json({'status': 'ok', 'database': 'ok', 'error': null});
    if (request.headers['Tildeck-Protocol'] != '1') return _error(400, 'unsupported_protocol');
    final body = request.body.isEmpty ? const <String, dynamic>{} : jsonDecode(request.body) as Map<String, dynamic>;

    switch ((request.method, path)) {
      case ('POST', '/api/account/prelogin'):
        return _json({'kdf': preloginKdf ?? account?['kdf'] ?? _kdf});
      case ('POST', '/api/account/register'):
        if (registration == 'closed') return _error(403, 'registration_closed');
        if (registration == 'invite' && body['invite_code'] == null) return _error(403, 'registration_invite_required');
        if (usedInvites.contains(body['invite_code'])) return _error(403, 'invalid_invite');
        if (account?['email'] == body['email']) return _error(409, 'email_taken');
        if (body['invite_code'] case final String code) usedInvites.add(code);
        account = body;
        final device = body['device'] as Map<String, dynamic>;
        return _json(_signedIn(_addDevice(device['id'] as String, device['name'] as String, 'active')));
      case ('POST', '/api/account/signin'):
        return _signin(body);
      case ('POST', '/api/account/restore'):
        return _restore(body, request.headers['authorization']);
      case ('POST', '/api/devices/claim'):
        return _claim(body);
      case ('POST', '/api/account/recovery/start'):
        if (!_recoveryOk(body)) return _error(401, 'recovery_failed');
        final refused = _secondFactor(body, 'recovery_failed');
        if (refused != null) return refused;
        return _json({
          'vault_id': account!['vault_id'],
          'wrap_rk': account!['wrap_rk'],
          'erase_at': eraseAt?.toIso8601String(),
        });
      case ('POST', '/api/account/recovery/complete'):
        if (!_recoveryOk(body)) return _error(401, 'recovery_failed');
        final refused = _secondFactor(body, 'recovery_failed');
        if (refused != null) return refused;
        _setPassword(body['new'] as Map<String, dynamic>);
        eraseAt = null;
        _revokeOthers(null);
        final device = body['device'] as Map<String, dynamic>;
        return _json(_signedIn(_addDevice(device['id'] as String, device['name'] as String, 'active')));
    }

    final token = (request.headers['authorization'] ?? '').replaceFirst('Bearer ', '');
    if (!tokens.contains(token)) return _error(401, 'unauthorized');
    final caller = devices.values.where((d) => d['token'] == token).firstOrNull;
    if (eraseAt != null) return _scheduled();
    final revokes = path.startsWith('/api/devices/') && path.endsWith('/revoke');
    if (_twoFactorBlocks && !revokes && !_allowedWithoutTwoFactor.contains(path)) {
      return _error(403, 'totp_setup_required');
    }

    if (_relays(request.method, path, body) case final answer?) return answer;
    if (_backups(request.method, path, body) case final answer?) return answer;

    if (teams?.answer(accountId, request, body) case final answer?) return answer;
    if (request.method == 'GET' && path == '/api/account') {
      return _json({
        'email': account?['email'] ?? 'user@example.test',
        'email_verified': emailVerified,
        'locale': 'en',
        'totp_enabled': totpEnabled,
        if (!older) ...{
          'totp_required': totpRequired,
          'totp_required_from': totpRequired && !totpEnabled
              ? (totpDue ?? DateTime.utc(2026)).toUtc().toIso8601String()
              : null,
          'email_change_available': sendsEmail,
          'pending_email': pendingEmail,
          'deletion_days': deletionDays,
          'approval_code_required': true,
          'relay_agents_available': relaysAvailable,
          'teams_available': teams?.on ?? false,
        },
        'devices': [
          for (final d in devices.values)
            {
              'id': d['id'],
              'name': d['name'],
              'status': d['status'],
              'created_at': '2026-09-30T09:00:00Z',
              'last_seen_at': d['status'] == 'active' ? '2026-09-30T11:30:00Z' : null,
              'current': identical(d, caller),
            },
        ],
      });
    }
    if (request.method == 'POST' && path == '/api/account/password') {
      if (body['auth_key'] != account!['auth_key']) return _error(401, 'invalid_credentials');
      final refused = _secondFactor(body, 'invalid_credentials');
      if (refused != null) return refused;
      _setPassword(body['new'] as Map<String, dynamic>);
      if (body['keep_other_devices'] != true) _revokeOthers(caller);
      passwordChanges++;
      return http.Response('', 204);
    }
    if (request.method == 'POST' && path == '/api/account/verify-email/resend') {
      if (resendsLeft == 0) return _error(429, 'rate_limited');
      resendsLeft--;
      return http.Response('', 204);
    }
    if (request.method == 'DELETE' && path == '/api/account/email') {
      pendingEmail = null;
      return http.Response('', 204);
    }
    if (request.method == 'POST' && path == '/api/account/email') {
      if (!sendsEmail) return _error(503, 'email_unavailable');
      if (!(body['email'] as String).contains('@')) return _error(422, 'invalid_email');
      final refused = _owner(body);
      if (refused != null) return refused;
      final email = (body['email'] as String).toLowerCase();
      if (email == account!['email']) return _error(409, 'email_taken');
      pendingEmail = email;
      return http.Response('', 204);
    }
    if (request.method == 'POST' && path == '/api/account/recovery-key') {
      final refused = _owner(body);
      if (refused != null) return refused;
      account!
        ..['recovery_auth_key'] = body['recovery_auth_key']
        ..['wrap_rk'] = body['wrap_rk'];
      return http.Response('', 204);
    }
    if (request.method == 'POST' && path == '/api/account/delete') {
      final refused = _owner(body);
      if (refused != null) return refused;
      if (deletionDays < (body['deletion_days'] as int)) {
        return _error(409, 'deletion_days_changed', deletionDays: deletionDays);
      }
      if (deletionDays == 0) {
        account = null;
        devices.clear();
        tokens.clear();
        records.clear();
        return _json({'erase_at': null});
      }
      eraseAt = DateTime.now().toUtc().add(Duration(days: deletionDays));
      return _json({'erase_at': eraseAt!.toIso8601String()});
    }
    if (request.method == 'POST' && path == '/api/devices/revoke-others') {
      final count = devices.values.where((d) => !identical(d, caller) && d['status'] != 'revoked').length;
      _revokeOthers(caller);
      return _json({'count': count});
    }
    if (request.method == 'POST' && path == '/api/account/totp/start') {
      if (totpEnabled) return _error(409, 'totp_already_enabled');
      totpPending = true;
      return _json({
        'secret': totpSecret,
        'uri': 'otpauth://totp/Tildeck:user%40example.test?secret=$totpSecret&issuer=Tildeck',
        'qr_image': 'data:image/svg+xml;base64,',
      });
    }
    if (request.method == 'POST' && (path == '/api/account/totp/confirm' || path == '/api/account/totp/disable')) {
      final confirming = path.endsWith('confirm');
      if (confirming && totpEnabled) return _error(409, 'totp_already_enabled');
      if (confirming ? !totpPending : !totpEnabled) return _error(409, 'totp_not_enabled');
      if (!confirming && totpRequired) return _error(409, 'totp_required_by_server');
      if (body['code'] != totpCode) return _error(401, 'invalid_totp');
      totpEnabled = confirming;
      totpPending = false;
      return http.Response('', 204);
    }
    final action = RegExp(r'^/api/devices/([^/]+)/(approve|revoke)$').firstMatch(path);
    if (request.method == 'POST' && action != null) {
      final device = devices[action[1]];
      if (device == null) return _error(404, 'device_not_found');
      if (action[2] == 'approve') {
        if (!older && body['code'] != approvalCode) return _error(403, 'wrong_approval_code');
        device['status'] = 'active';
      } else {
        device
          ..['status'] = 'revoked'
          ..['claim'] = null;
        tokens.remove(device['token']);
      }
      return http.Response('', 204);
    }

    if (refuse != null) return _error(403, refuse!);
    if (path != '/api/sync/records') return _error(404, 'not_found');
    if (request.method == 'GET') return _pull(int.parse(request.url.queryParameters['since'] ?? '0'));
    final sent = (body['changes'] as List).cast<Map<String, dynamic>>();
    if (sent.any((r) => ((r['ct'] as String?)?.length ?? 0) > longestCiphertext)) return _error(422, 'invalid_request');
    return _push(body);
  }

  int passwordChanges = 0;

  http.Response? _owner(Map<String, dynamic> body) {
    if (body['auth_key'] != account!['auth_key']) return _error(401, 'invalid_credentials');
    return _secondFactor(body, 'invalid_credentials');
  }

  http.Response _scheduled() => http.Response(
    jsonEncode({'error': 'account_deletion_scheduled', 'erase_at': eraseAt!.toIso8601String()}),
    403,
    headers: {'content-type': 'application/json'},
  );

  bool _recoveryOk(Map<String, dynamic> body) =>
      account != null &&
      body['email'] == account!['email'] &&
      body['recovery_auth_key'] == account!['recovery_auth_key'];

  void _setPassword(Map<String, dynamic> next) {
    account!
      ..['kdf'] = next['kdf']
      ..['auth_key'] = next['auth_key']
      ..['wrap_pw'] = next['wrap_pw'];
  }

  void _revokeOthers(Map<String, dynamic>? keep) {
    for (final d in devices.values) {
      if (identical(d, keep) || d['status'] == 'revoked') continue;
      d
        ..['status'] = 'revoked'
        ..['claim'] = null;
      tokens.remove(d['token']);
    }
  }

  static const _kdf = {'alg': 'argon2id13', 'ops': 3, 'mem': 67108864, 'salt': 'AAAAAAAAAAAAAAAAAAAAAA=='};

  Map<String, dynamic> _addDevice(String id, String name, String status) {
    final device = <String, dynamic>{
      'id': id,
      'name': name,
      'status': status,
      'token': testSecret(),
      'claim': testSecret(),
    };
    if (status == 'active') tokens.add(device['token'] as String);
    return devices[id] = device;
  }

  Map<String, Object?> _signedIn(Map<String, dynamic> device) {
    tokens.add(device['token'] as String);
    return {
      'device_token': device['token'],
      'email_verified': emailVerified,
      if (!older) 'totp_setup_required': _twoFactorBlocks,
      'vault': {'vault_id': account!['vault_id'], 'kdf': account!['kdf'], 'wrap_pw': account!['wrap_pw']},
    };
  }

  http.Response? _wrongCredentials(Map<String, dynamic> body) {
    if (account == null || body['email'] != account!['email'] || body['auth_key'] != account!['auth_key']) {
      return _error(401, 'invalid_credentials');
    }
    return null;
  }

  http.Response _restore(Map<String, dynamic> body, String? authorization) {
    final wrong = _wrongCredentials(body);
    if (wrong != null) return wrong;
    if (eraseAt == null) return _error(409, 'deletion_not_scheduled');
    final refused = _secondFactor(body, 'invalid_credentials');
    if (refused != null) return refused;
    final known = devices[(body['device'] as Map<String, dynamic>)['id']];
    if (known != null && known['status'] == 'revoked') return _error(409, 'device_revoked');
    eraseAt = null;
    if (known == null || known['status'] != 'active') return _waitForApproval(body);
    if (authorization != 'Bearer ${known['token']}') return _signInKnown(known, body);
    return _json({'status': 'active', 'signed_in': _signedIn(known)});
  }

  http.Response _signin(Map<String, dynamic> body) {
    final refused = _wrongCredentials(body) ?? _secondFactor(body, 'invalid_credentials');
    if (refused != null) return refused;
    if (eraseAt != null) return _scheduled();
    final known = devices[(body['device'] as Map<String, dynamic>)['id']];
    if (known != null && known['status'] == 'revoked') return _error(409, 'device_revoked');
    return known != null && known['status'] == 'active' ? _signInKnown(known, body) : _waitForApproval(body);
  }

  http.Response _signInKnown(Map<String, dynamic> known, Map<String, dynamic> body) {
    if (tokens.remove(known['token'])) return _waitForApproval(body);
    known['token'] = testSecret();
    return _json({'status': 'active', 'signed_in': _signedIn(known)});
  }

  http.Response _waitForApproval(Map<String, dynamic> body) {
    final info = body['device'] as Map<String, dynamic>;
    final device = _addDevice(info['id'] as String, info['name'] as String, 'pending');
    return http.Response(
      jsonEncode({
        'status': 'pending',
        'device_id': device['id'],
        'claim_token': device['claim'],
        if (!older) 'approval_code': shownApprovalCode ?? approvalCode,
        'email_approval': true,
      }),
      202,
      headers: {'content-type': 'application/json'},
    );
  }

  http.Response _claim(Map<String, dynamic> body) {
    final device = devices[body['device_id']];
    if (device == null || device['claim'] == null || device['claim'] != body['claim_token']) {
      return _error(401, 'invalid_token');
    }
    if (device['status'] == 'pending') return _error(409, 'device_pending');
    if (device['status'] != 'active') return _error(409, 'device_revoked');
    if (eraseAt != null) return _scheduled();
    device['claim'] = null;
    return _json(_signedIn(device));
  }

  http.Response _error(int status, String code, {int? deletionDays}) => http.Response(
    jsonEncode({'error': code, 'deletion_days': ?deletionDays}),
    status,
    headers: {'content-type': 'application/json'},
  );

  http.Response _json(Object body) =>
      http.Response(jsonEncode(body), 200, headers: {'content-type': 'application/json'});

  http.Response _pull(int since) {
    final newer = records.values.where((r) => (r['revision'] as int) > since).toList()
      ..sort((a, b) => (a['revision'] as int).compareTo(b['revision'] as int));
    final page = newer.take(pullLimit).toList();
    final cursor = page.isEmpty ? (since > revision ? since : revision) : page.last['revision'] as int;
    return _json({'records': page, 'revision': cursor, 'more': newer.length > pullLimit});
  }

  Future<http.Response> _push(Map<String, dynamic> body) async {
    pushes++;
    await duringPush?.call();
    final accepted = <Map<String, Object>>[], conflicts = <Map<String, Object?>>[];
    for (final change in (body['changes'] as List).cast<Map<String, dynamic>>()) {
      final id = change['id'] as String;
      final current = records[id];
      final expected = (current == null ? 0 : current['version'] as int) + 1;
      if (change['version'] != expected) {
        conflicts.add({'id': id, 'reason': 'version_conflict', 'current': current});
        continue;
      }
      revision++;
      records[id] = {
        'id': id,
        'version': change['version'],
        'deleted': change['deleted'],
        'nonce': change['nonce'],
        'ct': change['ct'],
        'revision': revision,
      };
      accepted.add({'id': id, 'version': change['version'] as int, 'revision': revision});
    }
    if (losesPushAnswers) throw http.ClientException('connection lost');
    return _json({'accepted': accepted, 'conflicts': conflicts, 'revision': revision});
  }
}

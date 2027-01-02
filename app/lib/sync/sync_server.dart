import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:tildeck_api/api.dart' as api;

import '../server_check.dart';
import '../teams/team_crypto.dart' show PublicMemberKeys;
import '../teams/team_event.dart' show SignedTeamEvent;
import '../vault/vault.dart';
import '../vault/vault_crypto.dart';

/// A request the server refused or never answered. [code] is the server's
/// stable error code (server/app/protocol.py); null when there was no
/// answer or the answer was not a Tildeck error.
class SyncFailure implements Exception {
  const SyncFailure(this.status, this.code, {this.eraseAt, this.deletionDays});

  /// 0 when the server was not reached.
  final int status;
  final String? code;

  final DateTime? eraseAt;
  final int? deletionDays;

  bool get unreachable => status == 0 || status >= 500;

  bool get missingOnServer => code != 'device_not_found' && (status == 404 || status == 405);

  @override
  String toString() => 'SyncFailure($status, $code)';
}

/// The account and vault keys a signed-in device receives.
class SignedIn {
  const SignedIn({
    required this.token,
    required this.emailVerified,
    required this.vaultId,
    required this.kdf,
    required this.wrapPw,
    this.twoFactorSetupRequired = false,
  });

  final String token;
  final bool emailVerified;
  final bool twoFactorSetupRequired;
  final String vaultId;
  final KdfParams kdf;
  final Sealed wrapPw;
}

sealed class SigninOutcome {
  const SigninOutcome();
}

class SigninActive extends SigninOutcome {
  const SigninActive(this.signedIn);
  final SignedIn signedIn;
}

class SigninPending extends SigninOutcome {
  const SigninPending({
    required this.deviceId,
    required this.claimToken,
    required this.emailApproval,
    this.approvalCode,
  });
  final String deviceId;
  final String claimToken;
  final String? approvalCode;
  final bool emailApproval;
}

class AccountDetails {
  const AccountDetails(this._view, {required this.changesAccount});

  final api.AccountView _view;

  final bool changesAccount;

  String get email => _view.email;
  bool get emailVerified => _view.emailVerified;
  String? get pendingEmail => _view.pendingEmail;
  bool get emailChangeAvailable => _view.emailChangeAvailable;
  int get deletionDays => _view.deletionDays;
  List<api.DeviceView> get devices => _view.devices;
  bool get hasWaitingDevice => devices.any((device) => device.status == api.DeviceViewStatusEnum.pending);

  bool get approvalNeedsCode => _view.approvalCodeRequired;
  bool get twoFactorOn => _view.totpEnabled;
  bool get twoFactorRequired => _view.totpRequired;
  DateTime? get twoFactorDue => _view.totpRequiredFrom;
  bool get relaysAvailable => _view.relayAgentsAvailable;
  bool get teamsAvailable => _view.teamsAvailable;
}

class PullPage {
  const PullPage(this.records, this.revision, this.more);
  final List<StoredRecord> records;
  final int revision;
  final bool more;
}

class SharedPullPage extends PullPage {
  const SharedPullPage(this.generation, super.records, super.revision, super.more);
  final int generation;
}

class PushResult {
  const PushResult(this.accepted, this.conflicts, this.revision);

  /// The changes the server stored, as they were sent.
  final List<StoredRecord> accepted;

  /// Refused changes, with the server's current record (null when the
  /// server has no such record).
  final List<(String, StoredRecord?)> conflicts;

  final int revision;
}

/// The sync server's account and sync API (docs/security-model.md), over the
/// client generated from server/openapi.json. Every request carries the
/// protocol version; signed-in requests carry the device token.
/// A secret for an authenticator app, as text and as an otpauth address
/// (shown as a QR code).
class TotpSetup {
  const TotpSetup({required this.secret, required this.uri});

  final String secret;
  final String uri;
}

class SyncServer {
  SyncServer(String baseAddress, {http.Client? client})
    : _client = api.ApiClient(basePath: baseAddress)..client = client ?? http.Client();

  final api.ApiClient _client;

  api.AccountApi get _account => api.AccountApi(_client);
  api.SyncApi get _sync => api.SyncApi(_client);
  api.RelayApi get _relay => api.RelayApi(_client);
  api.TeamsApi get _teams => api.TeamsApi(_client);
  api.BackupApi get _backup => api.BackupApi(_client);
  api.SharedVaultsApi get _sharedVaults => api.SharedVaultsApi(_client);

  static String _bearer(String token) => 'Bearer $token';

  static String b64(List<int> bytes) => base64.encode(bytes);

  Future<T> _call<T>(Future<T?> Function() request) async {
    final T? result;
    try {
      result = await request();
    } on api.ApiException catch (e) {
      if (e.innerException != null) throw const SyncFailure(0, null);
      String? code;
      DateTime? eraseAt;
      int? deletionDays;
      try {
        final body = jsonDecode(e.message ?? '');
        if (body is Map && body['error'] is String) code = body['error'] as String;
        if (body is Map) eraseAt = DateTime.tryParse('${body['erase_at']}');
        if (body is Map) deletionDays = int.tryParse('${body['deletion_days']}');
      } on FormatException {
        code = null;
      }
      throw SyncFailure(e.code, code, eraseAt: eraseAt, deletionDays: deletionDays);
    }
    if (result == null && null is! T) throw const SyncFailure(0, null);
    return result as T;
  }

  static api.KdfParams _kdfOut(KdfParams k) =>
      api.KdfParams(alg: 'argon2id13', ops: k.opsLimit, mem: k.memLimit, salt: b64(k.salt));

  static KdfParams _kdfIn(api.KdfParams k) =>
      KdfParams.fromJson({'alg': k.alg, 'ops': k.ops, 'mem': k.mem, 'salt': k.salt});

  static api.ModelSealed _sealedOut(Sealed s) => api.ModelSealed(nonce: b64(s.nonce), ct: b64(s.ciphertext));

  static Sealed _sealedIn(api.ModelSealed s) => Sealed.fromJson({'nonce': s.nonce, 'ct': s.ct});

  static SignedIn _signedIn(api.SignedIn s) => SignedIn(
    token: s.deviceToken,
    emailVerified: s.emailVerified,
    twoFactorSetupRequired: s.totpSetupRequired,
    vaultId: s.vault.vaultId,
    kdf: _kdfIn(s.vault.kdf),
    wrapPw: _sealedIn(s.vault.wrapPw),
  );

  /// The Argon2id parameters and salt for [email]. The server answers for
  /// any address, so this reveals nothing about which accounts exist.
  Future<KdfParams> prelogin(String email) async {
    final res = await _call(
      () => _account.prelogin(api.PreloginRequest(email: email), tildeckProtocol: kProtocolVersion),
    );
    return _kdfIn(res.kdf);
  }

  Future<SignedIn> register({
    required String email,
    required String locale,
    required String vaultId,
    required KdfParams kdf,
    required List<int> authKey,
    required List<int> recoveryAuthKey,
    required Sealed wrapPw,
    required Sealed wrapRk,
    required String deviceId,
    required String deviceName,
    String? inviteCode,
  }) async {
    final res = await _call(
      () => _account.register(
        api.RegisterRequest(
          email: email,
          locale: locale,
          vaultId: vaultId,
          kdf: _kdfOut(kdf),
          authKey: b64(authKey),
          recoveryAuthKey: b64(recoveryAuthKey),
          wrapPw: _sealedOut(wrapPw),
          wrapRk: _sealedOut(wrapRk),
          device: api.DeviceInfo(id: deviceId, name: deviceName),
          inviteCode: inviteCode,
        ),
        tildeckProtocol: kProtocolVersion,
      ),
    );
    return _signedIn(res);
  }

  Future<SigninOutcome> signin({
    required String email,
    required List<int> authKey,
    required String deviceId,
    required String deviceName,
    String? totpCode,
  }) async => _signinOutcome(
    await _call(
      () => _account.signin(
        _signinRequest(email, authKey, deviceId, deviceName, totpCode),
        tildeckProtocol: kProtocolVersion,
      ),
    ),
  );

  Future<SigninOutcome> restore({
    required String email,
    required List<int> authKey,
    required String deviceId,
    required String deviceName,
    String? totpCode,
    String? heldToken,
  }) async => _signinOutcome(
    await _call(
      () => _account.restoreAccount(
        _signinRequest(email, authKey, deviceId, deviceName, totpCode),
        tildeckProtocol: kProtocolVersion,
        authorization: heldToken == null ? null : _bearer(heldToken),
      ),
    ),
  );

  static api.SigninRequest _signinRequest(
    String email,
    List<int> authKey,
    String deviceId,
    String deviceName,
    String? totpCode,
  ) => api.SigninRequest(
    email: email,
    authKey: b64(authKey),
    device: api.DeviceInfo(id: deviceId, name: deviceName),
    totpCode: totpCode,
  );

  static SigninOutcome _signinOutcome(api.SigninResult res) {
    final signedIn = res.signedIn;
    if (res.status == api.SigninResultStatusEnum.active && signedIn != null) return SigninActive(_signedIn(signedIn));
    final deviceIdOut = res.deviceId, claimToken = res.claimToken;
    if (deviceIdOut == null || claimToken == null) throw const SyncFailure(0, null);
    return SigninPending(
      deviceId: deviceIdOut,
      claimToken: claimToken,
      emailApproval: res.emailApproval ?? false,
      approvalCode: res.approvalCode,
    );
  }

  /// The device token of an approved device. Before approval the server
  /// answers 409 `device_pending`.
  Future<SignedIn> claim(String deviceId, String claimToken) async {
    final res = await _call(
      () => _account.claimDevice(
        api.ClaimRequest(deviceId: deviceId, claimToken: claimToken),
        tildeckProtocol: kProtocolVersion,
      ),
    );
    return _signedIn(res);
  }

  Future<AccountDetails> account(String token) => _call(() async {
    final answer = await _account.getAccountWithHttpInfo(
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    );
    final body = utf8.decode(answer.bodyBytes, allowMalformed: true);
    if (answer.statusCode >= 400) throw api.ApiException(answer.statusCode, body);
    final Object? json;
    try {
      json = jsonDecode(body);
    } on FormatException {
      return null;
    }
    final view = api.AccountView.fromJson(json);
    return view == null ? null : AccountDetails(view, changesAccount: json is Map && json.containsKey('deletion_days'));
  });

  Future<void> approve(String token, String deviceId, String? code) => _call(
    () => _account.approveDevice(
      deviceId,
      api.ApproveRequest(code: code ?? ''),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> revoke(String token, String deviceId) =>
      _call(() => _account.revokeDevice(deviceId, tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<void> revokeOthers(String token) =>
      _call(() => _account.revokeOtherDevices(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<String> version() async => (await _call(() => api.HealthApi(_client).getServerInfo())).version;

  Future<List<api.RelayAgentView>> relays(String token) =>
      _call(() => _relay.listRelayAgents(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<api.AddedRelayAgent> addRelay(String token, String name) => _call(
    () => _relay.addRelayAgent(
      api.NewRelayAgent(name: name),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> removeRelay(String token, String agentId) =>
      _call(() => _relay.removeRelayAgent(agentId, tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<api.BackupOverview> backups(String token) =>
      _call(() => _backup.listBackupDestinations(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<api.HostKeyView> backupHostKey(String token, String host, int port) => _call(
    () => _backup.readBackupHostKey(
      api.HostKeyRequest(host: host, port: port),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> addBackupDestination(
    String token, {
    required List<int> authKey,
    required String? totpCode,
    required api.DestinationOptions options,
    required int keep,
  }) => _call(
    () => _backup.addBackupDestination(
      api.NewBackupDestination(authKey: b64(authKey), totpCode: totpCode, options: options, keep: keep),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> keepBackups(String token, String destinationId, int keep) => _call(
    () => _backup.changeBackupDestination(
      destinationId,
      api.BackupDestinationChange(keep: keep),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> removeBackupDestination(String token, String destinationId) => _call(
    () => _backup.removeBackupDestination(
      destinationId,
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<List<api.BackupFileView>> backupFiles(String token, String destinationId) => _call(
    () => _backup.listBackupFiles(destinationId, tildeckProtocol: kProtocolVersion, authorization: _bearer(token)),
  );

  Future<Uint8List> backupFile(String token, String destinationId, String fileId) => _call(() async {
    final answer = await _backup.downloadBackupFileWithHttpInfo(
      destinationId,
      fileId,
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    );
    if (answer.statusCode >= 400) {
      throw api.ApiException(answer.statusCode, utf8.decode(answer.bodyBytes, allowMalformed: true));
    }
    return answer.bodyBytes;
  });

  Future<api.MemberKeysView> publishMemberKeys(String token, PublicMemberKeys keys) => _call(
    () => _teams.publishMemberKeys(
      api.NewMemberKeys(signingKey: keys.signing, receivingKey: keys.receiving),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<api.TeamsOverview> teams(String token) =>
      _call(() => _teams.teamsOverview(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  static String _inPath(String teamId) => teamId.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');

  Future<List<SignedTeamEvent>> teamEvents(String token, String teamId, {int after = 0}) async {
    final events = <SignedTeamEvent>[];
    while (true) {
      final page = await _call(
        () => _teams.readTeam(
          _inPath(teamId),
          after: after + events.length,
          tildeckProtocol: kProtocolVersion,
          authorization: _bearer(token),
        ),
      );
      for (final event in page.events) {
        events.add(SignedTeamEvent(base64.decode(event.event), base64.decode(event.signature)));
      }
      if (page.events.isEmpty || after + events.length >= page.number) return events;
    }
  }

  static api.NewEvent _eventOut(SignedTeamEvent event, Map<String, Uint8List> sealedKeys) => api.NewEvent(
    event: b64(event.bytes),
    signature: b64(event.signature),
    sealedKeys: sealedKeys.map((account, key) => MapEntry(account, b64(key))),
  );

  Future<void> createTeam(String token, SignedTeamEvent event) => _call(
    () =>
        _teams.createTeam(_eventOut(event, const {}), tildeckProtocol: kProtocolVersion, authorization: _bearer(token)),
  );

  Future<void> changeTeam(
    String token,
    String teamId,
    SignedTeamEvent event, {
    Map<String, Uint8List> sealedKeys = const {},
  }) => _call(
    () => _teams.changeTeam(
      _inPath(teamId),
      _eventOut(event, sealedKeys),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> leaveTeam(String token, String teamId) =>
      _call(() => _teams.leaveTeam(_inPath(teamId), tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<api.SentInvitation> inviteToTeam(String token, String teamId, String email) => _call(
    () => _teams.inviteToTeam(
      _inPath(teamId),
      api.NewInvitation(email: email),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> acceptTeamInvitation(String token, String invitationId) => _call(
    () => _teams.acceptTeamInvitation(invitationId, tildeckProtocol: kProtocolVersion, authorization: _bearer(token)),
  );

  Future<void> announceEndOfAccess(
    String token,
    String teamId,
    String vaultId,
    String accountId, {
    required bool staysAsReader,
  }) => _call(
    () => _teams.announceEndOfAccess(
      _inPath(teamId),
      vaultId,
      accountId,
      api.NewNotice(staysAsReader: staysAsReader),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> takeBackEndOfAccess(String token, String teamId, String vaultId, String accountId) => _call(
    () => _teams.takeBackEndOfAccess(
      _inPath(teamId),
      vaultId,
      accountId,
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  static StoredRecord _sharedRecordIn(api.SharedRecordView r) => StoredRecord(
    id: r.id,
    version: r.version,
    deleted: r.deleted,
    sealed: Sealed(base64.decode(r.nonce), base64.decode(r.ct)),
    author: r.author,
    signature: base64.decode(r.signature),
  );

  static api.NewSharedRecord _sharedRecordOut(StoredRecord r) => api.NewSharedRecord(
    id: r.id,
    version: r.version,
    deleted: r.deleted,
    nonce: b64(r.sealed!.nonce),
    ct: b64(r.sealed!.ciphertext),
    signature: b64(r.signature!),
  );

  Future<SharedPullPage> pullShared(String token, String vaultId, int since) async {
    final res = await _call(
      () => _sharedVaults.pullSharedRecords(
        vaultId,
        since: since,
        tildeckProtocol: kProtocolVersion,
        authorization: _bearer(token),
      ),
    );
    return SharedPullPage(res.generation, [for (final r in res.records) _sharedRecordIn(r)], res.revision, res.more);
  }

  Future<PushResult> pushShared(String token, String vaultId, int generation, List<StoredRecord> changes) async {
    final res = await _call(
      () => _sharedVaults.pushSharedRecords(
        vaultId,
        api.SharedPush(generation: generation, changes: [for (final change in changes) _sharedRecordOut(change)]),
        tildeckProtocol: kProtocolVersion,
        authorization: _bearer(token),
      ),
    );
    final sent = {for (final c in changes) c.id: c};
    return PushResult(
      [
        for (final a in res.accepted)
          if (sent[a.id] case final c? when c.version == a.version) c,
      ],
      [for (final c in res.conflicts) (c.id, c.current == null ? null : _sharedRecordIn(c.current!))],
      res.revision,
    );
  }

  Future<void> replaceSharedKey(
    String token,
    String vaultId,
    SignedTeamEvent event, {
    required Map<String, Uint8List> sealedKeys,
    required int revision,
    required List<StoredRecord> records,
  }) => _call(
    () => _sharedVaults.replaceSharedVaultKey(
      vaultId,
      api.NewGeneration(
        event: b64(event.bytes),
        signature: b64(event.signature),
        sealedKeys: sealedKeys.map((account, key) => MapEntry(account, b64(key))),
        revision: revision,
        records: [for (final record in records) _sharedRecordOut(record)],
      ),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> replaceRecoveryKey(
    String token, {
    required List<int> authKey,
    required List<int> recoveryAuthKey,
    required Sealed wrapRk,
    String? totpCode,
  }) => _call(
    () => _account.replaceRecoveryKey(
      api.RecoveryKeyChange(
        authKey: b64(authKey),
        totpCode: totpCode,
        recoveryAuthKey: b64(recoveryAuthKey),
        wrapRk: _sealedOut(wrapRk),
      ),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> changeEmail(String token, {required List<int> authKey, required String email, String? totpCode}) =>
      _call(
        () => _account.changeEmail(
          api.EmailChange(authKey: b64(authKey), totpCode: totpCode, email: email),
          tildeckProtocol: kProtocolVersion,
          authorization: _bearer(token),
        ),
      );

  Future<void> cancelEmailChange(String token) =>
      _call(() => _account.cancelEmailChange(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  Future<DateTime?> deleteAccount(
    String token, {
    required List<int> authKey,
    required int shownDays,
    String? totpCode,
  }) async {
    final res = await _call(
      () => _account.deleteAccount(
        api.DeletionRequest(authKey: b64(authKey), deletionDays: shownDays, totpCode: totpCode),
        tildeckProtocol: kProtocolVersion,
        authorization: _bearer(token),
      ),
    );
    return res.eraseAt;
  }

  /// A new secret for two-factor sign-in; on only once a code from it is
  /// confirmed.
  Future<TotpSetup> startTotp(String token) async {
    final res = await _call(() => _account.startTotp(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));
    return TotpSetup(secret: res.secret, uri: res.uri);
  }

  Future<void> confirmTotp(String token, String code) => _call(
    () => _account.confirmTotp(
      api.TotpCode(code: code),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> disableTotp(String token, String code) => _call(
    () => _account.disableTotp(
      api.TotpCode(code: code),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<void> resendVerification(String token) =>
      _call(() => _account.resendVerification(tildeckProtocol: kProtocolVersion, authorization: _bearer(token)));

  static api.NewPassword _newPassword(KdfParams kdf, List<int> authKey, Sealed wrapPw) =>
      api.NewPassword(kdf: _kdfOut(kdf), authKey: b64(authKey), wrapPw: _sealedOut(wrapPw));

  /// Re-wraps the vault key under a new master password. Other devices are
  /// signed out unless [keepOtherDevices].
  Future<void> changePassword(
    String token, {
    required List<int> currentAuthKey,
    required KdfParams kdf,
    required List<int> authKey,
    required Sealed wrapPw,
    required bool keepOtherDevices,
    String? totpCode,
  }) => _call(
    () => _account.changePassword(
      api.PasswordChange(
        authKey: b64(currentAuthKey),
        new_: _newPassword(kdf, authKey, wrapPw),
        keepOtherDevices: keepOtherDevices,
        totpCode: totpCode,
      ),
      tildeckProtocol: kProtocolVersion,
      authorization: _bearer(token),
    ),
  );

  Future<({String vaultId, Sealed wrapRk, DateTime? eraseAt})> startRecovery(
    String email,
    List<int> recoveryAuthKey, {
    String? totpCode,
  }) async {
    final res = await _call(
      () => _account.startRecovery(
        api.RecoveryStart(email: email, recoveryAuthKey: b64(recoveryAuthKey), totpCode: totpCode),
        tildeckProtocol: kProtocolVersion,
      ),
    );
    return (vaultId: res.vaultId, wrapRk: _sealedIn(res.wrapRk), eraseAt: res.eraseAt);
  }

  /// Sets the new master password, signs out every other device, and signs
  /// in this one.
  Future<SignedIn> completeRecovery({
    required String email,
    required List<int> recoveryAuthKey,
    required KdfParams kdf,
    required List<int> authKey,
    required Sealed wrapPw,
    required String deviceId,
    required String deviceName,
    String? totpCode,
  }) async {
    final res = await _call(
      () => _account.completeRecovery(
        api.RecoveryComplete(
          email: email,
          recoveryAuthKey: b64(recoveryAuthKey),
          new_: _newPassword(kdf, authKey, wrapPw),
          device: api.DeviceInfo(id: deviceId, name: deviceName),
          totpCode: totpCode,
        ),
        tildeckProtocol: kProtocolVersion,
      ),
    );
    return _signedIn(res);
  }

  static StoredRecord _recordIn(api.StoredRecord r) => StoredRecord(
    id: r.id,
    version: r.version,
    deleted: r.deleted,
    // A tombstone may carry its deletion marker.
    sealed: r.ct == null || r.nonce == null ? null : Sealed.fromJson({'nonce': r.nonce, 'ct': r.ct}),
  );

  Future<PullPage> pull(String token, int since) async {
    final res = await _call(
      () => _sync.pullRecords(since: since, tildeckProtocol: kProtocolVersion, authorization: _bearer(token)),
    );
    return PullPage([for (final r in res.records) _recordIn(r)], res.revision, res.more);
  }

  Future<PullPage> pullAll(String token) async {
    final records = <String, StoredRecord>{};
    var cursor = 0, more = true;
    while (more) {
      final page = await pull(token, cursor);
      for (final record in page.records) {
        records[record.id] = record;
      }
      cursor = page.revision;
      more = page.more;
    }
    return PullPage(records.values.toList(), cursor, false);
  }

  /// Sends up to 500 changes (the server's limit per push).
  Future<PushResult> push(String token, List<StoredRecord> changes) async {
    final res = await _call(
      () => _sync.pushRecords(
        api.PushRequest(
          changes: [
            for (final c in changes)
              api.SyncRecord(
                id: c.id,
                version: c.version,
                deleted: c.deleted,
                nonce: c.sealed == null ? null : b64(c.sealed!.nonce),
                ct: c.sealed == null ? null : b64(c.sealed!.ciphertext),
              ),
          ],
        ),
        tildeckProtocol: kProtocolVersion,
        authorization: _bearer(token),
      ),
    );
    final sent = {for (final c in changes) c.id: c};
    return PushResult(
      [
        for (final a in res.accepted)
          if (sent[a.id] case final c? when c.version == a.version) c,
      ],
      [for (final c in res.conflicts) (c.id, c.current == null ? null : _recordIn(c.current!))],
      res.revision,
    );
  }
}

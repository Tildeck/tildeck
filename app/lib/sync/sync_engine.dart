import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';

import '../vault/vault.dart';
import 'sync_server.dart';

/// Why the last sync did not finish. Each maps to a localized message.
enum SyncProblem {
  /// No answer from the server; it runs again later.
  unreachable,

  /// The account's email address is not confirmed yet.
  emailNotConfirmed,

  /// The device was revoked, or its token expired: sign in again.
  signedOut,

  twoFactorRequired,

  deletionScheduled,

  /// This app and the server speak different sync protocols.
  unsupportedProtocol,

  /// Anything else the server refused.
  failed,

  notSaved,

  /// The server lost records it had accepted: restored from a backup, or
  /// not to be trusted. This device's changes wait for the user.
  serverBehind,
}

class _AccountChanged implements Exception {
  const _AccountChanged();
}

class SyncEngine extends ChangeNotifier {
  SyncEngine({
    required this.vault,
    SyncServer Function(String address)? serverFor,
    this.changeDelay = const Duration(milliseconds: 700),
    this.activeInterval = const Duration(seconds: 15),
    this.interval = const Duration(minutes: 1),
  }) : _serverFor = serverFor ?? SyncServer.new,
       _lastStatus = vault.status,
       _signIn = vault.account {
    vault.addListener(_onVault);
  }

  final PersonalVault vault;
  final SyncServer Function(String address) _serverFor;
  final Duration changeDelay;

  final Duration activeInterval;

  final Duration interval;

  /// The most changes one push carries: the server's limit.
  static const pushLimit = 500;

  /// The most ciphertext bytes one push carries, well under the server's
  /// 16 MiB cap on a request (base64 adds a third).
  static const pushBytes = 8 * 1024 * 1024;

  /// [records] in pushes within [pushLimit] and [pushBytes]. A record over
  /// [pushBytes] on its own goes alone.
  static List<List<StoredRecord>> pushChunks(List<StoredRecord> records) {
    final chunks = <List<StoredRecord>>[];
    var chunk = <StoredRecord>[];
    var bytes = 0;
    for (final r in records) {
      final size = (r.sealed?.ciphertext.length ?? 0) + (r.sealed?.nonce.length ?? 0);
      if (chunk.isNotEmpty && (chunk.length == pushLimit || bytes + size > pushBytes)) {
        chunks.add(chunk);
        chunk = [];
        bytes = 0;
      }
      chunk.add(r);
      bytes += size;
    }
    if (chunk.isNotEmpty) chunks.add(chunk);
    return chunks;
  }

  /// Rounds of pushing per sync: a conflict won locally is pushed again in
  /// the next round, so one round is rarely followed by more than one.
  static const _pushRounds = 3;

  Future<void> Function(SyncServer server, SyncAccount account)? afterOwnVault;

  static const detailsLifetime = Duration(minutes: 2);

  bool _confirmRevision = true;

  bool _running = false;
  bool _again = false;
  bool _disposed = false;
  Timer? _changeTimer;
  Timer? _nextTimer;
  VaultStatus _lastStatus;

  bool get active => _active;
  bool _active = true;
  set active(bool value) {
    if (value == _active) return;
    _active = value;
    if (!_signedInAndOpen) return;
    if (value) {
      sync();
    } else {
      _scheduleNext();
    }
  }

  bool get _signedInAndOpen => vault.status == VaultStatus.unlocked && vault.account != null;

  void _scheduleNext() {
    _nextTimer?.cancel();
    _nextTimer = Timer(_active && problem == null ? activeInterval : interval, sync);
  }

  bool get running => _running;
  DateTime? lastSynced;
  SyncProblem? problem;

  AccountDetails? get details => _details;
  AccountDetails? _details;
  DateTime? _detailsAt;
  int _latestDetailsRequest = 0;

  SyncAccount? _signIn;

  SyncServer? _server;
  String? _serverAddress;

  SyncServer serverFor(String address) {
    if (_serverAddress != address) {
      _server = _serverFor(address);
      _serverAddress = address;
    }
    return _server!;
  }

  void _onVault() {
    final status = vault.status;
    final opened = status == VaultStatus.unlocked && _lastStatus != VaultStatus.unlocked;
    _lastStatus = status;
    if (!_signedInAndOpen) {
      _changeTimer?.cancel();
      _nextTimer?.cancel();
      _nextTimer = null;
      problem = null;
      _signIn = null;
      _forgetDetails();
      if (status == VaultStatus.missing || (status == VaultStatus.unlocked && vault.account == null)) lastSynced = null;
      return;
    }
    if (!vault.account!.isSameSignIn(_signIn)) {
      _signIn = vault.account;
      problem = null;
      _forgetDetails();
    } else if (problem == SyncProblem.deletionScheduled && vault.account!.eraseAt == null) {
      problem = null;
    }
    if (opened) {
      _confirmRevision = true;
      sync();
      return;
    }
    if (_nextTimer == null) _scheduleNext();
    if (!_running) _sendChangesSoon();
  }

  void _forgetDetails() {
    _latestDetailsRequest++;
    _details = null;
    _detailsAt = null;
  }

  Future<void> loadDetails() async {
    final account = vault.account;
    if (account == null) return;
    final request = ++_latestDetailsRequest;
    try {
      final details = await _answer(account, serverFor(account.server).account(account.token));
      if (request != _latestDetailsRequest) return;
      _details = details;
      _detailsAt = clock.now();
      final now = vault.account!;
      final email = details.email.isEmpty ? now.email : details.email;
      if (email != now.email || now.eraseAt != null) {
        await vault.updateAccount(now.withEmail(email).withEraseAt(null));
      }
    } on _AccountChanged {
      return;
    } on SyncFailure catch (e) {
      await noteRefusal(account, e);
      rethrow;
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> reloadDetails() async {
    try {
      await loadDetails();
    } on SyncFailure {
      _forgetDetails();
      if (!_disposed) notifyListeners();
      rethrow;
    }
  }

  Future<void> _keepDetailsFresh() async {
    final at = _detailsAt;
    if (at != null && clock.now().difference(at) < detailsLifetime) return;
    try {
      await loadDetails();
    } on SyncFailure {
      return;
    }
  }

  Future<void> noteRefusal(SyncAccount account, SyncFailure failure) async {
    if (failure.code == 'account_deletion_scheduled' && failure.eraseAt != null) {
      await noteErasure(account, failure.eraseAt!);
    } else if (failure.code == 'totp_setup_required') {
      noteTwoFactorRequired(account);
    }
  }

  void noteTwoFactorRequired(SyncAccount account) {
    if (!account.isSameSignIn(vault.account)) return;
    problem = SyncProblem.twoFactorRequired;
    if (_details?.twoFactorRequired != true) _detailsAt = null;
    notifyListeners();
  }

  Future<void> noteErasure(SyncAccount account, DateTime eraseAt) async {
    if (!account.isSameSignIn(vault.account)) return;
    if (vault.account!.eraseAt != eraseAt) await vault.updateAccount(vault.account!.withEraseAt(eraseAt));
    if (_disposed || vault.account?.eraseAt != eraseAt) return;
    problem = SyncProblem.deletionScheduled;
    _forgetDetails();
    notifyListeners();
  }

  void syncSoon() {
    if (problem != null || !_signedInAndOpen) return;
    _changeTimer?.cancel();
    _changeTimer = Timer(changeDelay, sync);
  }

  void _sendChangesSoon() {
    if (vault.waitingChanges > 0) syncSoon();
  }

  /// Runs one sync. A request while one runs queues exactly one more, and
  /// completes when that one has run too.
  Future<void> sync() {
    final current = _current;
    if (current != null) {
      _again = true;
      return current;
    }
    if (_disposed) return Future.value();
    return _current = _run().whenComplete(() => _current = null);
  }

  Future<void>? _current;

  /// Completes when no sync is running: for tests that must not end while
  /// one still writes.
  @visibleForTesting
  Future<void> get idle => _current ?? Future.value();

  Future<void> _run() async {
    _running = true;
    _changeTimer?.cancel();
    notifyListeners();
    try {
      do {
        _again = false;
        await _syncOnce();
      } while (_again && !_disposed);
    } finally {
      _running = false;
      // Disposed while a request was on its way: nobody is listening.
      if (!_disposed) {
        if (_signedInAndOpen) {
          _scheduleNext();
          _sendChangesSoon();
        }
        notifyListeners();
      }
    }
  }

  Future<void> _syncOnce() async {
    final account = vault.account;
    if (vault.status != VaultStatus.unlocked || account == null) return;
    try {
      await _exchange(account);
    } on StateError {
      return;
    } on FileSystemException {
      problem = SyncProblem.notSaved;
    }
  }

  Future<void> _exchange(SyncAccount account) async {
    final server = serverFor(account.server);
    try {
      await _receive(server, account);
      if (await _sendAndSeeWhetherServerWentBack(server, account)) {
        vault.pullFromStart();
        await _receive(server, account);
        await _sendAndSeeWhetherServerWentBack(server, account);
      }
      await afterOwnVault?.call(server, account);
      if (!account.isSameSignIn(vault.account)) return;
      _confirmRevision = false;
      if (problem == SyncProblem.twoFactorRequired) _detailsAt = null;
      problem = vault.serverBehind.isEmpty ? null : SyncProblem.serverBehind;
      lastSynced = DateTime.now();
      if (vault.account?.eraseAt != null) await vault.updateAccount(vault.account!.withEraseAt(null));
      await _keepDetailsFresh();
    } on _AccountChanged {
      return;
    } on SyncFailure catch (e) {
      final current = vault.account;
      if (current == null || !account.isSameSignIn(current)) return;
      _confirmRevision = true;
      if (e.code == 'account_deletion_scheduled' && e.eraseAt != null) return noteErasure(account, e.eraseAt!);
      final deletionAhead = current.eraseAt?.isAfter(DateTime.now()) ?? false;
      problem = switch ((e.status, e.code)) {
        (_, 'email_not_verified') => SyncProblem.emailNotConfirmed,
        (_, 'unsupported_protocol') => SyncProblem.unsupportedProtocol,
        (_, 'totp_setup_required') => SyncProblem.twoFactorRequired,
        (401, _) => SyncProblem.signedOut,
        _ when e.unreachable && deletionAhead => SyncProblem.deletionScheduled,
        _ when e.unreachable && problem == SyncProblem.twoFactorRequired => SyncProblem.twoFactorRequired,
        _ when e.unreachable => SyncProblem.unreachable,
        _ => SyncProblem.failed,
      };
      final notBeingDeleted = switch (problem) {
        SyncProblem.twoFactorRequired || SyncProblem.emailNotConfirmed => true,
        SyncProblem.signedOut => deletionAhead,
        _ => false,
      };
      if (notBeingDeleted && current.eraseAt != null) await vault.updateAccount(current.withEraseAt(null));
      await noteRefusal(account, e);
      if (problem == SyncProblem.twoFactorRequired || problem == SyncProblem.emailNotConfirmed) {
        await _keepDetailsFresh();
      }
    }
  }

  Future<T> _answer<T>(SyncAccount account, Future<T> request) async {
    final answer = await request;
    if (!account.isSameSignIn(vault.account)) throw const _AccountChanged();
    return answer;
  }

  Future<void> _receive(SyncServer server, SyncAccount account) async {
    if (vault.cursor == 0) {
      final all = await _answer(account, server.pullAll(account.token));
      return vault.applyPulled(all.records, all.revision, everything: true);
    }
    var more = true;
    while (more) {
      final page = await _answer(account, server.pull(account.token, vault.cursor));
      await vault.applyPulled(page.records, page.revision);
      more = page.more;
    }
  }

  Future<bool> _sendAndSeeWhetherServerWentBack(SyncServer server, SyncAccount account) async {
    final pulled = vault.cursor, behind = vault.serverBehind.length;
    var wentBack = false;
    for (var round = 0; round < _pushRounds; round++) {
      final chunks = pushChunks([
        for (final r in vault.dirtyRecords)
          if (!r.behind) r,
      ]);
      final onlyAskForRevision = chunks.isEmpty && round == 0 && _confirmRevision;
      if (chunks.isEmpty && !onlyAskForRevision) break;
      for (final chunk in onlyAskForRevision ? const [<StoredRecord>[]] : chunks) {
        final unchanged = vault.sending(chunk);
        if (unchanged.isEmpty && chunk.isNotEmpty) continue;
        final result = await _answer(account, server.push(account.token, unchanged));
        await vault.applyPushed(accepted: result.accepted, conflicts: result.conflicts);
        if (result.revision < pulled) wentBack = true;
      }
    }
    return wentBack || vault.serverBehind.length > behind;
  }

  @override
  void dispose() {
    _disposed = true;
    vault.removeListener(_onVault);
    _changeTimer?.cancel();
    _nextTimer?.cancel();
    super.dispose();
  }
}

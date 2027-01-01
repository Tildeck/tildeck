import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:pointycastle/export.dart' as pc;

import '../local/local_shell.dart';
import '../one_at_a_time.dart';
import '../vault/models.dart' show KnownHostEntry;
import 'certificates.dart';
import 'charsets.dart';
import 'connection_log.dart';
import 'forwarded_agent.dart';
import 'host_key_order.dart';
import 'keys.dart' show KeyInfo;
import 'known_hosts.dart';
import 'password_prompt.dart';
import 'private_keys.dart';
import 'proxy.dart';
import 'relay.dart';
import 'security_key_pair.dart';
import 'serial_settings.dart';
import 'signer.dart';
import 'silence_watch.dart';
import 'watched_socket.dart';

export 'charsets.dart';

const modernAlgorithms = SSHAlgorithms(
  cipher: [
    SSHCipherType.chacha20poly1305,
    SSHCipherType.aes256ctr,
    SSHCipherType.aes128ctr,
    SSHCipherType.aes256gcm,
    SSHCipherType.aes128gcm,
  ],
);

final withOldAlgorithms = SSHAlgorithms(
  kex: [...modernAlgorithms.kex, SSHKexType.dhGexSha1, SSHKexType.dh14Sha1, SSHKexType.dh1Sha1],
  hostkey: [...modernAlgorithms.hostkey, SSHHostkeyType.rsaSha1],
  cipher: [
    ...modernAlgorithms.cipher,
    SSHCipherType.aes192ctr,
    SSHCipherType.aes256cbc,
    SSHCipherType.aes192cbc,
    SSHCipherType.aes128cbc,
  ],
  mac: [...modernAlgorithms.mac, SSHMacType.hmacMd5],
);

enum ConnectionProtocol { ssh, telnet, local, serial }

/// The usual speed of a serial console.
const defaultBaudRate = 115200;
const maxBaudRate = 4000000;

/// The terminal type a session announces when the host sets none.
const defaultTerminalType = 'xterm-256color';

class ConnectionTarget {
  const ConnectionTarget({
    required this.host,
    this.port = 22,
    required this.username,
    this.password,
    this.privateKey,
    this.passphrase,
    this.certificate,
    this.signers = const [],
    this.startupCommand,
    this.environment = const {},
    this.hostId,
    this.sharedVault,
    this.jump,
    this.agentKeys,
    this.proxy,
    this.relay,
    this.protocol = ConnectionProtocol.ssh,
    this.localShell,
    this.localName,
    this.terminalType = defaultTerminalType,
    this.charset = TerminalCharset.utf8,
    this.backspaceIsCtrlH = false,
    this.allowOldAlgorithms = false,
    this.onSignedIn,
    this.ownServerKey,
    this.mosh = false,
    this.moshCommand,
    this.serial = SerialSettings.usual,
  });

  /// A local terminal: [host] and [username] are unused.
  const ConnectionTarget.local(LocalShell shell, String name)
    : this(host: 'localhost', username: '', protocol: ConnectionProtocol.local, localShell: shell, localName: name);

  final String host;
  final int port;
  final String username;
  final String? password;

  /// A private key in PEM or OpenSSH format.
  final String? privateKey;
  final String? passphrase;

  /// An OpenSSH certificate for [privateKey]: signs in with it first.
  final String? certificate;

  final List<ExternalSigner> signers;

  /// Sent to the shell once it opens: a startup snippet.
  final String? startupCommand;

  /// Environment variables requested for the shell.
  final Map<String, String> environment;

  /// The saved host this target came from, for the history.
  final String? hostId;
  final String? sharedVault;

  /// The server to connect through; the connection to this target is
  /// tunneled inside it, so the address is as that server sees it.
  final ConnectionTarget? jump;

  /// Keys offered to the server through agent forwarding; null turns it
  /// off. Keys that cannot be read (a passphrase not saved) are left out.
  final List<({String privateKey, String? passphrase})>? agentKeys;

  /// The proxy to connect through, used only when this target is connected
  /// to directly; through a jump host, the jump host's own setting counts.
  final ProxyConfig? proxy;
  final RelayRoute? relay;

  /// Telnet has no sign-in of its own: the server asks in the terminal,
  /// and [password] is offered at its prompt.
  final ConnectionProtocol protocol;

  /// The shell a local terminal runs, and its name for the tab.
  final LocalShell? localShell;
  final String? localName;

  /// What the session tells the server it is (TERM).
  final String terminalType;
  final TerminalCharset charset;
  final bool backspaceIsCtrlH;
  final bool allowOldAlgorithms;

  final void Function(KnownHost serverKey)? onSignedIn;
  final OwnServerKey? ownServerKey;

  KnownHost? get keyThatGetsThePassword => password == null ? null : ownServerKey?.accepted;

  final bool mosh;
  final String? moshCommand;

  final SerialSettings serial;

  String get label {
    if (protocol == ConnectionProtocol.local) return localName ?? localShell?.executable ?? '';
    if (protocol == ConnectionProtocol.serial) return port == defaultBaudRate ? host : '$host $port';
    final defaultPort = protocol == ConnectionProtocol.telnet ? 23 : 22;
    final address = port == defaultPort
        ? host
        : host.contains(':')
        ? '[$host]:$port'
        : '$host:$port';
    return username.isEmpty ? address : '$username@$address';
  }

  ConnectionTarget withStartupCommand(String? command) => _copy(login: _login, startupCommand: command);

  ConnectionTarget withoutMosh() => _copy(login: _login, startupCommand: startupCommand, mosh: false);

  HostAddress get address => (host, port, sharedVault: sharedVault);
  HostAddress get knownAddress => (knownAs, port, sharedVault: sharedVault);

  Iterable<HostAddress> get addresses sync* {
    yield address;
    if (site != null) yield knownAddress;
    if (jump case final jump?) yield* jump.addresses;
  }

  RelayRoute? get site => jump == null ? relay : jump!.site;

  String get knownAs => switch (site) {
    final site? => KnownHostEntry.nameAt(host, site.agentId),
    null => host,
  };

  Iterable<Object> get _route sync* {
    yield (host, port);
    if (jump case final jump?) {
      yield* jump._route;
    } else if (proxy case final proxy?) {
      yield (proxy.kind, proxy.host, proxy.port);
    } else if (relay case final relay?) {
      yield relay.agentId;
    }
  }

  bool reachesSameAddress(ConnectionTarget other) =>
      protocol == other.protocol && listEquals([..._route], [...other._route]);

  bool reachesSameServer(ConnectionTarget other) => username == other.username && reachesSameAddress(other);

  bool signsInLike(ConnectionTarget other) =>
      password == other.password &&
      privateKey == other.privateKey &&
      passphrase == other.passphrase &&
      certificate == other.certificate &&
      sameSigners(signers, other.signers) &&
      switch ((jump, other.jump)) {
        (final mine?, final theirs?) => mine.signsInLike(theirs),
        (final mine, final theirs) => mine == theirs,
      };

  bool get usesKey => _login.usesKey;

  bool get _keyIsOnSecurityKey => privateKey != null && isOnSecurityKey(privateKey!);

  bool get usesSecurityKey => _keyIsOnSecurityKey || (jump?.usesSecurityKey ?? false);

  bool get needsConfirmation => password == null && (privateKey == null ? signers.isNotEmpty : _keyIsOnSecurityKey);

  ConnectionTarget? hop(String? via) => via == null || via == label ? this : jump?.hop(via);

  ConnectionTarget signingInWith(LoginDetails login, {String? via}) => via == null || via == label
      ? _copy(login: login, startupCommand: startupCommand)
      : _copy(
          login: _login,
          startupCommand: startupCommand,
          jump: jump?.signingInWith(login, via: via),
        );

  LoginDetails get _login => LoginDetails(
    username: username,
    password: password,
    privateKey: privateKey,
    passphrase: passphrase,
    certificate: certificate,
    signers: signers,
    onSignedIn: onSignedIn,
    ownServerKey: ownServerKey,
  );

  ConnectionTarget _copy({
    required LoginDetails login,
    required String? startupCommand,
    ConnectionTarget? jump,
    bool? mosh,
  }) => ConnectionTarget(
    host: host,
    port: port,
    username: login.username,
    password: login.password,
    privateKey: login.privateKey,
    passphrase: login.passphrase,
    certificate: login.certificate,
    signers: login.signers,
    startupCommand: startupCommand,
    environment: environment,
    hostId: hostId,
    sharedVault: sharedVault,
    jump: jump ?? this.jump,
    agentKeys: agentKeys,
    proxy: proxy,
    relay: relay,
    protocol: protocol,
    localShell: localShell,
    localName: localName,
    terminalType: terminalType,
    charset: charset,
    backspaceIsCtrlH: backspaceIsCtrlH,
    allowOldAlgorithms: allowOldAlgorithms,
    onSignedIn: login.onSignedIn,
    ownServerKey: login.ownServerKey,
    mosh: mosh ?? this.mosh,
    moshCommand: moshCommand,
    serial: serial,
  );
}

class OwnServerKey {
  OwnServerKey(this.accepted);

  KnownHost? accepted;
}

class LoginDetails {
  const LoginDetails({
    required this.username,
    this.password,
    this.privateKey,
    this.passphrase,
    this.certificate,
    this.signers = const [],
    this.onSignedIn,
    this.ownServerKey,
  });

  final String username;
  final String? password;
  final String? privateKey;
  final String? passphrase;
  final String? certificate;
  final List<ExternalSigner> signers;
  final void Function(KnownHost serverKey)? onSignedIn;
  final OwnServerKey? ownServerKey;

  bool get usesKey => privateKey != null || signers.isNotEmpty;
}

/// Why a connection failed. Each one maps to a localized message.
enum ConnectProblem {
  unreachable,
  timeout,
  authFailed,
  hostKeyRejected,
  keyInvalid,
  keyPassphraseRequired,
  keyPassphraseWrong,
  keyNotConfirmed,
  keyUnavailable,
  keyGone,
  disconnected,
  noCommonAlgorithm,

  /// A local terminal's shell could not start.
  localShellFailed,

  /// A serial port could not open: missing, or in use.
  serialFailed,

  relayOffline,
  relayMissing,
  relayNotAllowed,
  relayTurnedOff,
  relayFull,
  relayRateLimited,
  relayServerFailing,
  relayRefused,
  relayUnsupported,

  moshIndirect,

  moshMissing,
  moshFailed,

  moshBlocked,

  noFreeChannel;

  bool get isMosh => switch (this) {
    moshIndirect || moshMissing || moshFailed || moshBlocked => true,
    _ => false,
  };
}

class ConnectException implements Exception {
  const ConnectException(this.problem, [this.detail, this.via, this.repeatable = true]);
  final ConnectProblem problem;
  final String? detail;

  /// The jump host the failure happened at, when not the target itself.
  final String? via;

  final bool repeatable;

  @override
  String toString() => 'ConnectException($problem${detail == null ? '' : ': $detail'})';
}

final _signedInInteractively = Expando<bool>();
final _signedByExternalKey = Expando<bool>();
final _refusals = Expando<ConnectException? Function()>();
final _latencies = Expando<ValueListenable<Duration?>>();

ValueListenable<Duration?>? latencyOf(SSHClient client) => _latencies[client];

ConnectException? refusalEnding(SSHClient? client) => client == null ? null : _refusals[client]?.call();

ConnectException lostConnection(SSHClient client) => _endOf(client, repeatable: _signedInInteractively[client] != true);

ConnectException droppedConnection(SSHClient? client) =>
    _endOf(client, repeatable: client == null || _signedByExternalKey[client] != true);

ConnectException _endOf(SSHClient? client, {required bool repeatable}) {
  final refusal = refusalEnding(client);
  return ConnectException(
    refusal?.problem ?? ConnectProblem.disconnected,
    refusal?.detail,
    refusal?.via,
    repeatable && (refusal?.repeatable ?? true),
  );
}

extension KeysOfTargets on KnownHosts {
  Future<KnownHost?> keyOf(ConnectionTarget target) async =>
      await lookup(target.knownAddress) ??
      (target.site == null ? null : await lookup(target.address)) ??
      target.keyThatGetsThePassword;

  Future<HostKeyCheck> checkFor(ConnectionTarget target, KnownHost presented) async {
    final saved = await _savedCheckFor(target, presented), own = target.keyThatGetsThePassword;
    if (own == null) return saved;
    if (own.fingerprint != presented.fingerprint) {
      return (status: HostKeyStatus.changed, previous: own, mayTrust: saved.mayTrust);
    }
    return saved.status == HostKeyStatus.unknown
        ? (status: HostKeyStatus.trusted, previous: null, mayTrust: true)
        : saved;
  }

  Future<HostKeyCheck> _savedCheckFor(ConnectionTarget target, KnownHost presented) async {
    final known = await check(target.knownAddress, presented);
    if (target.site == null || known.status != HostKeyStatus.unknown) return known;
    final direct = await check(target.address, presented);
    if (direct.status == HostKeyStatus.trusted) await trustSilently(target.knownAddress, presented);
    return direct;
  }
}

/// Asks the user whether to trust a host key. Called only for an unknown or
/// a changed key; a trusted key connects without asking.
typedef HostKeyPrompt =
    Future<bool> Function({
      required ConnectionTarget target,
      required KnownHost presented,
      required HostKeyStatus status,
      KnownHost? previous,
    });

/// Asks the user for what a server's keyboard-interactive sign-in wants
/// beyond the saved password: a one-time code, say. Returns one answer per
/// prompt, or null when the user cancels.
typedef LoginPrompt =
    Future<List<String>?> Function({
      required ConnectionTarget target,
      required String name,
      required String instruction,
      required List<SSHUserInfoPrompt> prompts,
    });

class SshConnector {
  SshConnector({required this.knownHosts, this.timeout = const Duration(seconds: 15)});

  final KnownHosts knownHosts;
  final Duration timeout;

  Duration? Function() keepAlive = () => defaultKeepAlive;
  static const defaultKeepAlive = Duration(seconds: 10);

  bool Function() postQuantum = () => true;

  /// Shows a keyboard-interactive server's questions to the user; set by
  /// the screen that opens connections. Without it, only the saved password
  /// answers them.
  LoginPrompt? askLogin;

  UseSecurityKey? useSecurityKey;

  final _signing = OneAtATime();

  /// The answers to a keyboard-interactive request: the saved [password]
  /// for the first prompt that asks for a password (once per connection,
  /// so a wrong one is not sent again), and the user's answers, through
  /// [ask], for the rest. Null when someone must answer and nobody can, or
  /// the user cancels: the server then moves on or refuses.
  static Future<List<String>?> answerLogin(
    SSHUserInfoRequest request, {
    required String? password,
    required bool passwordUsed,
    required void Function() onPasswordUsed,
    Future<List<String>?> Function(List<SSHUserInfoPrompt> prompts)? ask,
  }) async {
    final answers = List<String?>.filled(request.prompts.length, null);
    var used = passwordUsed;
    for (final (i, prompt) in request.prompts.indexed) {
      if (password != null && !used && !prompt.echo && asksForAccountPassword(prompt.promptText)) {
        answers[i] = password;
        used = true;
        onPasswordUsed();
      }
    }
    final open = [
      for (final (i, answer) in answers.indexed)
        if (answer == null) i,
    ];
    if (open.isNotEmpty) {
      if (ask == null) return null;
      final typed = await ask([for (final i in open) request.prompts[i]]);
      if (typed == null || typed.length != open.length) return null;
      for (final (j, i) in open.indexed) {
        answers[i] = typed[j];
      }
    }
    return answers.cast<String>();
  }

  Future<SSHClient> connect(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
    bool askUser = true,
  }) async {
    final steps = log ?? ConnectionLog();
    final ask = askUser ? askLogin ?? this.askLogin : null;
    final sign = askUser ? askToSign : null;
    final client = await _throughJump(
      target,
      (jump) => connect(
        jump,
        promptHostKey: promptHostKey,
        askLogin: ask,
        askToSign: sign,
        onClient: onClient,
        onBanner: onBanner,
        log: steps,
        askUser: askUser,
      ),
      (via) => _connect(target, promptHostKey, ask, sign, via, onClient, onBanner, steps),
      (c) => c.done,
    );
    _signedInInteractively[client] = steps.interactive;
    _signedByExternalKey[client] = steps.signedByExternalKey;
    return client;
  }

  Future<bool> acceptsKey(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    void Function(SSHClient client)? onClient,
  }) async {
    final log = ConnectionLog();
    var signerAccepted = false;
    Future<Uint8List?> stopOnceAccepted(Future<Uint8List> Function() sign) async {
      signerAccepted = true;
      return null;
    }

    try {
      final client = await _throughJump(
        target,
        (jump) => connect(jump, promptHostKey: promptHostKey, onClient: onClient, log: log),
        (via) => _connect(target, promptHostKey, null, stopOnceAccepted, via, onClient, null, log),
        (c) => c.done,
      );
      client.close();
      return true;
    } on ConnectException catch (e) {
      if (signerAccepted) return true;
      if (e.problem != ConnectProblem.authFailed || e.via != null) rethrow;
      return log.entries.any((entry) => entry.step == LogStep.partlyAccepted && entry.server == target.label);
    }
  }

  Future<SSHSocket> openSocket(
    ConnectionTarget target, {
    required HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign = signWithoutAsking,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog? log,
  }) {
    final steps = log ?? ConnectionLog();
    return _throughJump(
      target,
      (jump) => connect(
        jump,
        promptHostKey: promptHostKey,
        askLogin: askLogin,
        askToSign: askToSign,
        onClient: onClient,
        onBanner: onBanner,
        log: steps,
      ),
      (via) => _logged(target, steps, () => _socketFor(target, via, steps)),
      (s) => s.done,
    );
  }

  Future<T> _throughJump<T>(
    ConnectionTarget target,
    Future<SSHClient> Function(ConnectionTarget jump) connectJump,
    Future<T> Function(SSHClient? via) open,
    Future<void> Function(T) doneOf,
  ) async {
    final jump = target.jump;
    if (jump == null) return open(null);
    final SSHClient via;
    try {
      via = await connectJump(jump);
    } on ConnectException catch (e) {
      throw ConnectException(e.problem, e.detail, e.via ?? jump.label, e.repeatable);
    }
    try {
      final opened = await open(via);
      unawaited(doneOf(opened).catchError((_) {}).whenComplete(via.close));
      return opened;
    } catch (_) {
      via.close();
      rethrow;
    }
  }

  Future<SSHClient> _connect(
    ConnectionTarget target,
    HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    SignPrompt? askToSign,
    SSHClient? via,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog log,
  ) {
    return _logged(target, log, () async {
      final key = await _keyOf(target);
      final signers = askToSign == null
          ? const <ExternalSigner>[]
          : [
              if ((key, useSecurityKey) case (final SecurityKeyPair key, final use?))
                SecurityKeySigner(key, use, certificate: target.certificate),
              ...target.signers,
            ];
      if (target.needsConfirmation && signers.isEmpty) throw const ConnectException(ConnectProblem.keyNotConfirmed);
      final agentKeys = await _agentIdentities(target.agentKeys);
      final known = await knownHosts.keyOf(target);
      final socket = await _socketFor(target, via, log);
      return _handshake(
        target,
        promptHostKey,
        askLogin,
        key == null || key is SecurityKeyPair ? const [] : _identities(target, key),
        signers,
        askToSign,
        agentKeys,
        known,
        socket,
        onClient,
        onBanner,
        log,
      );
    });
  }

  static Future<T> _logged<T>(ConnectionTarget target, ConnectionLog log, Future<T> Function() open) async {
    try {
      return await open();
    } on ConnectException catch (e) {
      log.fail(target.label, e.problem, e.detail);
      throw ConnectException(e.problem, e.detail, e.via, e.repeatable && !log.interactive && !target.needsConfirmation);
    }
  }

  Future<WatchedSocket> _socketFor(ConnectionTarget target, SSHClient? via, ConnectionLog log) async {
    final WatchedSocket socket;
    final proxy = target.proxy;
    final relay = target.relay;
    log.add(target.label, LogStep.connecting, '${target.host}:${target.port}');
    if (via != null) {
      log.add(target.label, LogStep.throughJump, target.jump!.label);
    } else if (proxy != null) {
      log.add(target.label, LogStep.throughProxy, proxy.label);
    } else if (relay != null) {
      log.add(target.label, LogStep.throughRelay, relay.name);
    }
    try {
      socket = via != null
          ? WatchedSocket(await via.forwardLocal(target.host, target.port).timeout(timeout), refusal: _refusals[via])
          : proxy != null
          ? WatchedSocket(await connectThroughProxy(proxy, target.host, target.port, timeout: timeout))
          : relay != null
          ? await _throughRelay(relay, target)
          : await _direct(target);
    } on ProxyException catch (e) {
      throw switch (e.problem) {
        ProxyProblem.unreachable => ConnectException(ConnectProblem.unreachable, e.detail, proxy!.label),
        ProxyProblem.authFailed => ConnectException(ConnectProblem.authFailed, e.detail, proxy!.label),
        ProxyProblem.protocol => ConnectException(ConnectProblem.disconnected, e.detail, proxy!.label),
        // The proxy is fine; the target is what it could not reach.
        ProxyProblem.targetFailed => ConnectException(ConnectProblem.unreachable, e.detail),
      };
    } on TimeoutException {
      throw const ConnectException(ConnectProblem.timeout);
    } on SocketException catch (e) {
      const connectionReset = {104, 54, 10054};
      final reset = connectionReset.contains(e.osError?.errorCode);
      throw ConnectException(reset ? ConnectProblem.disconnected : ConnectProblem.unreachable, e.message);
    } on OSError catch (e) {
      throw ConnectException(ConnectProblem.disconnected, e.message);
    } on SSHChannelOpenError catch (e) {
      // The jump host could not reach the target.
      throw ConnectException(ConnectProblem.unreachable, e.description);
    }
    log.add(target.label, LogStep.connected);
    return socket;
  }

  Future<WatchedSocket> _throughRelay(RelayRoute relay, ConnectionTarget target) async {
    final socket = await connectThroughRelay(relay, target.host, target.port, timeout: timeout);
    return WatchedSocket(socket, refusal: () => socket.refusal);
  }

  Future<WatchedSocket> _direct(ConnectionTarget target) async {
    final socket = await Socket.connect(target.host, target.port, timeout: timeout);
    return WatchedSocket(PlainSocket(socket), address: socket.remoteAddress);
  }

  static void _closeWhenSilent(SSHClient client, WatchedSocket socket, Duration interval) {
    final watch = SilenceWatch(
      interval: interval,
      takeHeard: socket.takeHeard,
      ping: client.ping,
      close: () {
        client.close();
        socket.destroy();
      },
    );
    _latencies[client] = watch.latency;
    client.done.whenComplete(watch.stop).ignore();
  }

  Future<SSHClient> _handshake(
    ConnectionTarget target,
    HostKeyPrompt promptHostKey,
    LoginPrompt? askLogin,
    List<LabelledIdentity> fromPrivateKey,
    List<ExternalSigner> signers,
    SignPrompt? askToSign,
    List<OpenSSHKeyPair>? agentKeys,
    KnownHost? known,
    WatchedSocket socket,
    void Function(SSHClient client)? onClient,
    void Function(String banner)? onBanner,
    ConnectionLog log,
  ) async {
    final server = target.label;
    late final Future<Uint8List> Function(ExternalSigner signer, Uint8List data) signed;
    final identities = [
      ...fromPrivateKey,
      for (final signer in signers) ...signerIdentities(signer, (signer, data) => signed(signer, data)),
    ];
    final watch = HandshakeWatch(log, server, [for (final identity in identities) identity.label]);
    if (target.allowOldAlgorithms) log.add(server, LogStep.oldAlgorithmsAllowed);
    var hostKeyRejected = false;
    KnownHost? acceptedKey;
    var passwordUsed = false;
    var timedOut = false;
    var settled = false;
    ConnectProblem? signerProblem;
    Timer? serverWait;
    late final SSHClient client;
    void waitForServer() {
      serverWait?.cancel();
      if (settled) return;
      serverWait = Timer(timeout, () {
        timedOut = true;
        client.close();
      });
    }

    void accept(KnownHost presented) {
      acceptedKey = presented;
      if (target.password != null) target.ownServerKey?.accepted = presented;
    }

    Future<T> waitForUser<T>(Future<T> Function() answer) async {
      serverWait?.cancel();
      try {
        return await answer();
      } finally {
        waitForServer();
      }
    }

    Future<Uint8List> inTurn(
      Uint8List data,
      Future<Uint8List> Function(SignRequest request) sign, {
      bool forwarded = false,
    }) => _signing.run(() async {
      if (client.isClosed) throw const SignerException(ConnectProblem.disconnected);
      final closed = client.done.catchError((_) {});
      return sign(SignRequest(server: server, data: data, closed: closed, forwarded: forwarded));
    });

    signed = (signer, data) async {
      log.add(server, LogStep.confirmKey);
      try {
        final signature = await waitForUser(() => askToSign!(() => inTurn(data, signer.sign)));
        return signature ?? (throw const SignerException(ConnectProblem.keyNotConfirmed));
      } on SignerException catch (e) {
        if (!client.isClosed) signerProblem = e.problem;
        rethrow;
      }
    };

    final algorithms = target.allowOldAlgorithms ? withOldAlgorithms : modernAlgorithms;
    client = SSHClient(
      socket,
      username: target.username,
      identities: identities.isEmpty ? null : [for (final identity in identities) identity.identity],
      algorithms: SSHAlgorithms(
        kex: postQuantum()
            ? algorithms.kex
            : [
                for (final kex in algorithms.kex)
                  if (kex != SSHKexType.mlkem768x25519) kex,
              ],
        hostkey: hostKeysPreferring(known, algorithms.hostkey),
        cipher: algorithms.cipher,
        mac: algorithms.mac,
      ),
      keepAliveInterval: null,
      printDebug: watch.onDebug,
      onUserauthBanner: onBanner,
      onPasswordRequest: target.password == null ? null : () => target.password,
      // Keyboard-interactive servers ask for the password this way, and for
      // anything else they want (a one-time code), which the user answers.
      onUserInfoRequest: target.password == null && askLogin == null
          ? null
          : (request) {
              final said = [request.name, request.instruction].where((s) => s.trim().isNotEmpty).join('\n');
              if (request.prompts.isEmpty && said.isNotEmpty) onBanner?.call(said);
              return answerLogin(
                request,
                password: target.password,
                passwordUsed: passwordUsed,
                onPasswordUsed: () => passwordUsed = true,
                ask: askLogin == null
                    ? null
                    : (prompts) => waitForUser(
                        () => askLogin(
                          target: target,
                          name: request.name,
                          instruction: request.instruction,
                          prompts: prompts,
                        ),
                      ),
              );
            },
      // Like ssh(1): a refused environment variable, agent forwarding, or pty
      // is skipped, and only a refused shell or command fails the session.
      pipelineChannelRequests: true,
      agentHandler: agentKeys == null
          ? null
          : ForwardedAgent(
              agentKeys,
              (key, data) => inTurn(data, (request) => useSecurityKey!(key, request), forwarded: true),
            ),
      onVerifyHostKey: (type, fingerprintBytes) async {
        final presented = KnownHost(type: type, fingerprint: utf8.decode(fingerprintBytes));
        log.add(server, LogStep.hostKey, '${presented.type} ${presented.fingerprint}');
        final (:status, :previous, :mayTrust) = await knownHosts.checkFor(target, presented);
        if (status == HostKeyStatus.trusted) {
          log.add(server, LogStep.hostKeyKnown);
          waitForServer();
          accept(presented);
          return true;
        }
        log.add(server, LogStep.hostKeyAsked);
        final accepted = await waitForUser(
          () => promptHostKey(target: target, presented: presented, status: status, previous: previous),
        );
        if (!accepted || !mayTrust) {
          hostKeyRejected = true;
          log.add(server, LogStep.hostKeyRefused);
          return false;
        }
        await knownHosts.trust(target.knownAddress, presented);
        log.add(server, LogStep.hostKeyTrusted);
        accept(presented);
        return true;
      },
    );

    _refusals[client] = socket.refusal;
    waitForServer();
    onClient?.call(client);
    try {
      await client.authenticated;
      if (keepAlive() case final interval?) _closeWhenSilent(client, socket, interval);
      log.add(server, LogStep.signedIn);
      target.onSignedIn?.call(acceptedKey!);
      return client;
    } catch (e) {
      client.close();
      final repeatable = !watch.triedToSignIn;
      if (signerProblem case final problem?) throw ConnectException(problem, null, null, false);
      if (socket.refusal?.call() case final refusal?) throw refusal;
      if (timedOut) throw ConnectException(ConnectProblem.timeout, null, null, repeatable);
      if (hostKeyRejected || e is SSHHostkeyError) throw const ConnectException(ConnectProblem.hostKeyRejected);
      if (e is SSHAuthAbortError && (acceptedKey == null || !watch.triedToSignIn)) {
        final reason = '${e.reason ?? e.message}';
        final algorithm = RegExp(r'No matching [a-z ]+').firstMatch(reason)?[0];
        throw algorithm == null
            ? ConnectException(ConnectProblem.disconnected, reason, null, repeatable)
            : ConnectException(ConnectProblem.noCommonAlgorithm, algorithm.trim());
      }
      if (e is SSHAuthError) throw const ConnectException(ConnectProblem.authFailed);
      if (e is TimeoutException) throw ConnectException(ConnectProblem.timeout, null, null, repeatable);
      throw ConnectException(ConnectProblem.disconnected, '$e', null, repeatable);
    } finally {
      settled = true;
      serverWait?.cancel();
      watch.finished();
    }
  }

  Future<List<OpenSSHKeyPair>?> _agentIdentities(List<({String privateKey, String? passphrase})>? keys) async {
    if (keys == null) return null;
    final opened = await Future.wait([
      for (final key in keys)
        _open(key.privateKey, key.passphrase).then<OpenSSHKeyPair?>((pair) => pair).catchError((_) => null),
    ]);
    return [
      for (final pair in opened.nonNulls)
        if (pair is! SecurityKeyPair || useSecurityKey != null) pair,
    ];
  }

  static Future<OpenSSHKeyPair> _open(String key, String? passphrase) => (passphrase?.isEmpty ?? true)
      ? Future.sync(() => openPrivateKey(key))
      : openPrivateKeyInBackground(key, passphrase: passphrase);

  static Future<OpenSSHKeyPair?> _keyOf(ConnectionTarget target) async {
    final key = target.privateKey?.trim();
    if (key == null || key.isEmpty) return null;
    try {
      return await _open(key, target.passphrase);
    } on PrivateKeyException catch (e) {
      throw ConnectException(switch (e.problem) {
        PrivateKeyProblem.passphraseNeeded => ConnectProblem.keyPassphraseRequired,
        PrivateKeyProblem.wrongPassphrase => ConnectProblem.keyPassphraseWrong,
        _ => ConnectProblem.keyInvalid,
      });
    }
  }

  static List<LabelledIdentity> _identities(ConnectionTarget target, OpenSSHKeyPair pair) {
    final info = KeyInfo.of(pair);
    final certificate = target.certificate == null ? null : readCertificate(target.certificate!);
    return [
      if (certificate != null)
        (identity: certificateIdentity(certificate, pair), label: '${certificate.type} ${certificate.keyId}'),
      (identity: pair, label: '${pair.type} ${info.fingerprint}'),
      if (target.allowOldAlgorithms && pair is OpenSSHRsaKeyPair)
        (identity: _sha1Identity(pair), label: 'ssh-rsa ${info.fingerprint}'),
    ];
  }

  static SSHIdentity _sha1Identity(OpenSSHRsaKeyPair pair) => SSHIdentity.custom(
    type: 'ssh-rsa',
    publicKey: pair.toPublicKey(),
    signer: (data) {
      final signer = pc.RSASigner(pc.SHA1Digest(), '06052b0e03021a')
        ..init(true, pc.PrivateKeyParameter<pc.RSAPrivateKey>(pc.RSAPrivateKey(pair.n, pair.d, pair.p, pair.q)));
      final signature = signer.generateSignature(data).bytes;
      final name = ascii.encode('ssh-rsa');
      return SSHRawSignature(
        (BytesBuilder()
              ..add(sshString(name))
              ..add(sshString(signature)))
            .takeBytes(),
      );
    },
  );
}

/// CSI (7-bit and the C1 form), OSC ended by BEL or ST, and two-character
/// escape sequences.
final _bannerEscapes = RegExp(r'(?:\x1b\[|\x9b)[0-?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)?|\x1b[ -/]*[0-~]');

/// A server's sign-in banner made safe to show in a terminal: its own text
/// and line breaks only, so it cannot move the cursor, change colors, or
/// send the terminal commands, as OpenSSH does.
String bannerText(String banner) {
  // Whole escape sequences go first, so none leaves its tail as text; then
  // every control character left.
  final plain = banner.replaceAll(_bannerEscapes, '').replaceAll('\r\n', '\n');
  final text = String.fromCharCodes([
    for (final rune in plain.runes)
      if (rune == 0x0a || rune == 0x09 || (rune >= 0x20 && rune != 0x7f && (rune < 0x80 || rune > 0x9f))) rune,
  ]).trimRight();
  return text.isEmpty ? '' : '${text.replaceAll('\n', '\r\n')}\r\n';
}

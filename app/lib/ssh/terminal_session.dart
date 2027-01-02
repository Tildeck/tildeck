import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

import '../activity.dart';
import '../local/local_shell.dart';
import '../mosh/session.dart';
import '../mosh/start.dart';
import '../settings/shortcuts.dart' show AppCommand;
import '../terminal/key_bar_layout.dart' show BarKey;
import '../terminal/reported_folder.dart';
import '../terminal/session_log.dart';
import '../terminal/session_marks.dart';
import '../terminal/sticky_modifiers.dart';
import '../vault/known_passwords.dart';
import '../vault/models.dart' show HostTint;
import '../vault/outside_text.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'autocomplete.dart';
import 'command_draft.dart';
import 'command_line.dart';
import 'argument_values.dart';
import 'command_options.dart';
import 'command_recorder.dart';
import 'connection_log.dart';
import 'containers.dart';
import 'host_os.dart';
import 'known_hosts.dart';
import 'limited_output.dart';
import 'path_completion.dart';
import 'reconnection.dart';
import 'serial.dart';
import 'server_monitor.dart';
import 'shared_connection.dart';
import 'shell_words.dart';
import 'signer.dart';
import 'startup_typing.dart';
import 'ssh_connector.dart';
import 'telnet.dart';
import 'watched_socket.dart';

enum SessionState { connecting, connected, closed }

typedef ContainerTab = ({TerminalSession origin, String command});

class TerminalSession extends ChangeNotifier {
  TerminalSession(
    this.target, {
    int scrollback = 10000,
    this.openSerial = openSerialPort,
    this.now = DateTime.now,
    this.container,
  }) {
    _carrier = container?.origin.client;
    container?.origin
      ?.._containerTabs.add(this)
      ..addListener(notifyListeners);
    terminal = _keyboard = _KeyboardTerminal(maxLines: scrollback);
    controller = TerminalController();
    _recorder = CommandRecorder(terminal, _ran);
    commandLine = CommandLine(terminal, line, fullScreen: _inFullScreen);
    _readPasswords();
    terminal.onTitleChange = _titled;
    terminal.onFolderChange = _folderReported;
    _keyboard.beforeAppInput = () => panel?.endWord();
    _keyboard.onPasted = (text) {
      if (state != SessionState.connected) return;
      for (final other in alsoTypedIn) {
        if (other.state == SessionState.connected) other._keyboard.pasteHere(text);
      }
    };
    _keyboard.onReleased = (encodedFor) {
      if (state != SessionState.connected) return;
      for (final other in alsoTypedIn) {
        final release = encodedFor(other.terminal);
        if (release != null && other.state == SessionState.connected) other._link?.write(other._keyboardBytes(release));
      }
    };
  }

  final ContainerTab? container;
  final _containerTabs = <TerminalSession>{};

  ConnectionTarget target;

  Vault? _vault;
  Vault? get vault => _vault;
  set vault(Vault? vault) {
    _vault?.removeListener(_readPasswords);
    _vault = vault?..addListener(_readPasswords);
    _readPasswords();
  }

  bool autoReconnect = true;

  String Function(SessionMark mark)? markText;

  final SerialOpener openSerial;
  final DateTime Function() now;
  late final Terminal terminal;
  late final _KeyboardTerminal _keyboard;

  Iterable<TerminalSession> alsoTypedIn = const [];
  late final TerminalController controller;

  SessionState state = SessionState.connecting;

  /// A name the user gave the tab; null shows the connection label.
  String? title;

  /// The saved host's name, when it came from one.
  String? hostName;

  /// The saved host's system and colour, for its mark on the tab.
  HostOs? os;
  HostTint? tint;

  /// Told the system the server runs, read once after connecting when set
  /// (for a host whose system is not known yet).
  void Function(HostOs os)? onOsDetected;

  /// What the tab is called: the user's name for it, else the host's,
  /// else the address.
  String get displayName => title ?? hostName ?? target.label;

  bool get namedByAddress => title == null && hostName == null;

  List<String> history = const [];

  bool readsServerHistory = true;

  bool _autocomplete = true;
  bool get autocomplete => _autocomplete && container == null;
  set autocomplete(bool on) => _autocomplete = on;

  bool _suggestionsPaused = false;
  bool get suggestionsPaused => _suggestionsPaused;
  set suggestionsPaused(bool paused) {
    if (paused == _suggestionsPaused) return;
    _suggestionsPaused = paused;
    notifyListeners();
  }

  PathCompletion? _paths;
  ArgumentValues? _values;
  bool _ranCommand = false;
  bool _awaitsEcho = false;

  final _passwordsInCommands = <String>{};
  int? _lineWithPassword;

  late KnownPasswords _passwords;

  void _readPasswords() {
    _passwords = KnownPasswords(
      _vault,
      hostId: target.hostId,
      address: target.host,
      signedInWith: target.password,
      typed: _passwordsInCommands,
    );
    _log?.hide(_passwords.all);
  }

  bool showsPassword(String text) => _passwords.areIn(text);

  String? lineToComplete() {
    _awaitsEcho = !commandLine.echoes;
    if (_awaitsEcho || _lineWithPassword == line.number) return null;
    final text = commandLine.text;
    return text == null || showsPassword(text) ? null : text;
  }

  List<Suggestion> wordSuggestions(String typed, {bool asksServer = true}) {
    if (typed.trimLeft().length < shortestTyped) return const [];
    final word = ShellWord.last(typed);
    if (word == null) return const [];
    return [
      for (final (:name, :description) in _optionsFor(word))
        Suggestion(
          '$typed${name.substring(word.text.length)}',
          kind: SuggestionKind.option,
          wordLabel: name,
          description: description,
        ),
      if (asksServer) ..._serverSuggestions(word),
    ];
  }

  bool _loadsOptions = false;
  bool _disposed = false;
  StartupTyping? _startup;

  List<CommandOption> _optionsFor(ShellWord word) {
    if (CommandOptions.bundled case final options?) return options.matching(word);
    if (!_loadsOptions) {
      _loadsOptions = true;
      CommandOptions.load().then((_) {
        if (!_disposed) notifyListeners();
      }).ignore();
    }
    return const [];
  }

  List<Suggestion> _serverSuggestions(ShellWord word) {
    final client = this.client;
    if (client == null || state != SessionState.connected || !_serverRunsCommands) return const [];
    final echoed = commandLine.isEchoed;
    if (!echoed) _awaitsEcho = true;
    Future<String> run(String command, String input) => _execute(client, command, input);
    final values = _values ??= ArgumentValues(run: run, changed: notifyListeners);
    final paths = _paths ??= PathCompletion(run: run, changed: notifyListeners);
    return [
      ...values.suggest(word, shellFolder: _reportedFolder, lineNumber: line.number, mayAsk: echoed),
      ...paths.suggest(word, shellFolder: _reportedFolder, lineNumber: line.number, mayAsk: echoed),
    ];
  }

  static const _longestLookup = Duration(seconds: 8);

  bool get _serverRunsCommands => _ranCommand || os != null;

  Future<String> _execute(SSHClient client, String command, String input) async {
    final opening = openChannelOn(client, () => client.execute(command));
    final output = await outputOf(opening, within: _longestLookup, input: _charset.encode(input));
    return _charset.decode(Stream.value(output)).join();
  }

  final line = LineTracker();
  late final CommandLine commandLine;

  final modifiers = StickyModifiers();

  final textSize = ValueNotifier<double?>(null);

  final programTitle = ValueNotifier<String?>(null);

  void _titled(String title) {
    final plain = withoutControls(title);
    _titledWhileRunning = true;
    programTitle.value = plain.isEmpty ? null : plain;
  }

  String? _running;
  String? get runningCommand => _running;

  bool _titledWhileRunning = false;
  bool get titledWhileRunning => _titledWhileRunning;

  void _started(String command) {
    _running = command;
    _titledWhileRunning = false;
  }

  void _finished() {
    if (_running == null) return;
    _running = null;
    notifyListeners();
  }

  String? _reportedFolder;

  String? get reportedFolder => _reportedFolder;

  Future<String?> findFolder() async {
    final client = this.client;
    if (reportedFolder != null || client == null || !_serverRunsCommands) return reportedFolder;
    return PathCompletion.folderOfShell((command, input) => _execute(client, command, input));
  }

  void _folderReported(String address) {
    _finished();
    final folder = folderFromAddress(address);
    if (folder == _reportedFolder) return;
    _reportedFolder = folder;
    notifyListeners();
  }

  void followTyping(bool on) {
    if (autocomplete == on) return;
    autocomplete = on;
    notifyListeners();
  }

  void readServerHistory(bool on) {
    if (readsServerHistory == on) return;
    readsServerHistory = on;
    final client = this.client;
    if (!on) {
      history = const [];
    } else if (client != null && state == SessionState.connected) {
      unawaited(_loadHistory(_run, client));
    }
    notifyListeners();
  }

  ServerMonitor? _usage;
  ServerMonitor? get usage => _usage ?? _onSameConnection?.usage;

  ContainerMonitor? _containers;
  ContainerMonitor? get containers => _containers ?? _onSameConnection?.containers;

  TerminalSession? get _onSameConnection => switch (container?.origin) {
    final origin? when origin.client == _carrier => origin,
    _ => null,
  };

  bool _isLookedAt() => _shown || _containerTabs.any((tab) => tab._shown);

  bool readsUsage = true;
  var _usageBroke = false;

  void readUsage(bool on) {
    if (readsUsage == on) return;
    readsUsage = on;
    on ? _openUsage(_run) : _closeUsage();
    notifyListeners();
  }

  Future<void> _openUsage(int run) async {
    bool isCurrent() => run == _run && state == SessionState.connected && readsUsage;
    final client = this.client;
    if (client == null || !isCurrent() || _usage != null || _usageBroke || !(os?.isLinux ?? _ranCommand)) return;
    _usageBroke = true;
    final source = await SshUsageSource.open(client);
    if (source == null) return;
    _usageBroke = false;
    if (!isCurrent()) return source.close();
    _usage = ServerMonitor(source, isShown: _isLookedAt);
    if (source.hasDocker) {
      _containers = ContainerMonitor(
        open: () => SshUsageSource.open(client, givesWay: false),
        run: client.runWithResult,
        isShown: _isLookedAt,
      );
    }
    notifyListeners();
  }

  void _closeUsage() {
    _usage?.dispose();
    _usage = null;
    _containers?.dispose();
    _containers = null;
  }

  final commands = <String>[];
  late CommandRecorder _recorder;

  void Function(String command)? onCommand;

  String? runOnce;
  String? typeOnce;

  ({
    void Function() focus,
    void Function(AppCommand command) run,
    void Function(BarKey key) press,
    ({double speed, void Function(TerminalKey key) onKey}) Function() arrows,
    CommandDraft draft,
    void Function() endWord,
  })?
  panel;

  void _ran(String entered) {
    final command = visibleCommand(entered);
    if (command.isEmpty || showsPassword(command)) return;
    commands
      ..remove(command)
      ..add(command);
    if (commands.length > 200) commands.removeAt(0);
    _started(command);
    onCommand?.call(command);
    notifyListeners();
  }

  /// The cursor's line asks for a password.
  bool atPasswordPrompt = false;
  bool _atYesNoQuestion = false;
  bool _atLoginPrompt = false;

  String? get offeredUsername {
    final offers = target.protocol == ConnectionProtocol.telnet && target.username.isNotEmpty;
    return offers && _atLoginPrompt && line.line == '' ? target.username : null;
  }

  void rename(String? name) {
    final trimmed = name?.trim();
    title = trimmed == null || trimmed.isEmpty ? null : trimmed;
    notifyListeners();
  }

  ConnectProblem? problem;

  bool wasConnected = false;

  bool answered = false;

  bool failedToConnect = false;

  late final Reconnection reconnection = Reconnection(
    allowed: () => autoReconnect && wasConnected && container == null,
    again: () {
      _release();
      unawaited(_connect(_connector!, attended: false));
    },
    changed: notifyListeners,
    now: now,
  );

  int get reconnectAttempt => reconnection.attempt;
  int? get reconnectIn => reconnection.waiting;

  bool get reconnecting => reconnectIn != null;

  bool unread = false;

  bool _shown = true;
  set shown(bool value) {
    final appears = value && !_shown;
    _shown = value;
    if (appears) {
      usage?.shownAgain();
      containers?.shownAgain();
    }
    if (!value || !unread) return;
    unread = false;
    notifyListeners();
  }

  bool _asking = false;

  bool get waitsForUser => _asking || (state == SessionState.connected && (atPasswordPrompt || _atYesNoQuestion));

  SshConnector? _connector;
  late HostKeyPrompt _promptHostKey;

  int _run = 0;
  bool _attended = true;

  final _clients = <SSHClient>[];

  SSHClient? get client => switch (_client) {
    final client? when !client.isClosed && !target.mosh => client,
    _ => null,
  };

  SSHSession? _shell;

  /// The jump host [problem] happened at, when not the target itself.
  String? problemVia;

  ConnectionLog connectionLog = ConnectionLog();

  SSHClient? _client;
  SSHClient? _carrier;
  _Link? _link;
  MoshSession? _mosh;

  Duration? get silence => state == SessionState.connected ? _mosh?.silence : null;

  ValueListenable<Duration?>? get latency => switch ((_mosh?.rtt, client)) {
    _ when state != SessionState.connected => null,
    (final rtt?, _) => ValueNotifier(Duration(microseconds: (rtt * 1000).round())),
    (_, final client?) => latencyOf(client),
    _ => null,
  };

  SessionLog? _log;
  SessionLog? get log => _log;
  set log(SessionLog? log) => _log = log?..hide(_passwords.all);

  final _subscriptions = <StreamSubscription<String>>[];

  Uint8List _keyboardBytes(String input) =>
      _charset.encode(target.backspaceIsCtrlH ? input.replaceAll('\x7f', '\b') : input);

  TerminalCharset get _charset => target.mosh ? TerminalCharset.utf8 : target.charset;

  bool get isSsh => target.protocol == ConnectionProtocol.ssh && container == null;

  Future<void> start(SshConnector connector, HostKeyPrompt promptHostKey) {
    _connector = connector;
    _promptHostKey = promptHostKey;
    return state == SessionState.closed ? Future.value() : _connect(connector);
  }

  Future<void> reconnect([ConnectionTarget? next]) async {
    final connector = _connector;
    if (connector == null) return;
    reconnection.attempt = 0;
    final portFreed = target.protocol == ConnectionProtocol.serial ? _link?.done : null;
    if (next != null) {
      if (!next.reachesSameAddress(target)) {
        runOnce = typeOnce = null;
        history = const [];
        _usageBroke = false;
      }
      target = next;
      _readPasswords();
    }
    _release();
    _close(null);
    final run = _run;
    await portFreed?.timeout(const Duration(seconds: 3), onTimeout: () {});
    if (run == _run) await _connect(connector);
  }

  Future<void> _connect(SshConnector connector, {bool attended = true}) async {
    final run = ++_run;
    _attended = attended;
    connector.knownHosts.hold(this, target.addresses);
    reconnection.stop();
    problem = null;
    problemVia = null;
    failedToConnect = false;
    connectionLog = ConnectionLog();
    answered = false;
    state = SessionState.connecting;
    notifyListeners();
    try {
      final link = await switch (target.protocol) {
        _ when container != null => _openContainer(run, container!),
        ConnectionProtocol.ssh when target.mosh => _openMosh(run, connector),
        ConnectionProtocol.ssh => _openSsh(run, connector),
        ConnectionProtocol.telnet => _openTelnet(run, connector),
        ConnectionProtocol.local => Future.sync(_openLocal),
        ConnectionProtocol.serial => Future.sync(_openSerial),
      };
      if (run != _run) return link.close();
      _link = link;
      if (wasConnected) _mark(SessionMark.reconnected);
      if (_mosh case final mosh?) {
        _recorder = CommandRecorder(mosh.server, _ran, fullScreen: _inFullScreen);
        mosh.show();
        _outputArrived();
      }

      _subscriptions.add(
        _charset.decode(link.output).listen((data) {
          terminal.write(data);
          _wrote(data);
        }),
      );
      terminal.onOutput = (data) {
        final input = _keyboard.typing ? modifiers.applyTo(data) : data;
        if (_keyboard.receiving) {
          userActivity.ping();
          _followTyped(input);
          _startup?.typed();
          if (autocomplete || atPasswordPrompt || _atLoginPrompt) notifyListeners();
        }
        link.write(_keyboard.receiving ? _keyboardBytes(input) : _charset.encode(input));
        if (!_keyboard.typing) return;
        final key = input == data ? _keyboard.pressed : null;
        for (final other in alsoTypedIn) {
          other._receive(key?.call(other.terminal) ?? input);
        }
      };
      terminal.onResize = (width, height, pixelWidth, pixelHeight) {
        link.resize(width, height, pixelWidth, pixelHeight);
        scheduleMicrotask(() {
          if (run == _run) notifyListeners();
        });
      };
      if (link.openedAt != (terminal.viewWidth, terminal.viewHeight)) {
        link.resize(terminal.viewWidth, terminal.viewHeight, 0, 0);
      }

      state = SessionState.connected;
      wasConnected = true;
      reconnection.connected();
      notifyListeners();
      final client = _client;
      if (client != null) {
        final asked = Future.wait([
          if (readsServerHistory) _loadHistory(run, client),
          if (onOsDetected != null) _detectOs(run, client),
        ]);
        unawaited(
          asked.whenComplete(() {
            if (run != _run) return;
            _mosh == null ? _openUsage(run) : _closeClients();
          }),
        );
      }
      final command = container == null ? runOnce ?? target.startupCommand : null;
      final waiting = typeOnce;
      runOnce = typeOnce = null;
      if (command != null && command.trim().isNotEmpty) {
        if (target.protocol == ConnectionProtocol.telnet) {
          _startup = StartupTyping(commandLine, () => this.run(command))..outputArrived();
        } else {
          this.run(command);
        }
      }
      if (waiting != null) _enterHere(waiting);

      await link.done;
      if (run != _run) return;
      final shell = _shell;
      final dropped = shell != null
          ? _carrier!.isClosed && shell.exitCode == null && shell.exitSignal == null
          : target.protocol == ConnectionProtocol.serial;
      dropped ? _closeDropped(repeatable: !connectionLog.signedByExternalKey) : _close(null);
    } on ConnectException catch (e) {
      if (run != _run) return;
      problemVia = e.via;
      if (e.problem.isMosh) connectionLog.fail(target.label, e.problem, e.detail);
      _close(e.problem, repeatable: e.repeatable);
    } catch (e) {
      if (run != _run) return;
      final opening = state == SessionState.connecting;
      if (opening) connectionLog.fail(target.label, ConnectProblem.disconnected, '$e');
      final repeatable = opening ? !(connectionLog.interactive || _isAnswer(e)) : !connectionLog.signedByExternalKey;
      _closeDropped(repeatable: repeatable);
    }
  }

  void _closeDropped({bool repeatable = true}) {
    final end = droppedConnection(_carrier);
    problemVia = end.via;
    _close(end.problem, repeatable: repeatable && end.repeatable);
  }

  bool _isAnswer(Object failure) =>
      failure is SSHChannelOpenError || failure is SSHChannelRequestError || !(_client?.isClosed ?? true);

  void _wrote(String data) {
    log?.add(data);
    _recorder.written();
    _outputArrived();
    final first = !answered;
    answered = true;
    if (_shown || unread) {
      if (first) notifyListeners();
      return;
    }
    unread = true;
    notifyListeners();
  }

  Future<T> _question<T>(int run, T declined, Future<T> Function() ask) async {
    if (run != _run || state != SessionState.connecting) return declined;
    _asking = true;
    notifyListeners();
    try {
      await vault?.whenUnlocked();
      if (run != _run || state != SessionState.connecting) return declined;
      final answer = await ask();
      return run == _run ? answer : declined;
    } finally {
      if (run == _run) {
        _asking = false;
        notifyListeners();
      }
    }
  }

  HostKeyPrompt _hostKeyPromptIn(int run) => ({required target, required presented, required status, previous}) async {
    if (status == HostKeyStatus.changed && !(vault?.isUnlocked ?? true)) return false;
    return _question(
      run,
      false,
      () => _promptHostKey(target: target, presented: presented, status: status, previous: previous),
    );
  };

  LoginPrompt? _loginPromptIn(int run, SshConnector connector) {
    final askLogin = connector.askLogin;
    if (askLogin == null) return null;
    return ({required target, required name, required instruction, required prompts}) =>
        _question(run, null, () => askLogin(target: target, name: name, instruction: instruction, prompts: prompts));
  }

  SignPrompt? _signPromptIn(int run) => _attended ? (sign) => _question(run, null, sign) : null;

  void _opened(int run, SSHClient client) => run == _run ? _clients.add(client) : client.close();

  void _mark(SessionMark mark) {
    final text = markText?.call(mark);
    if (text != null) terminal.write(markLine(mark, text, atLineStart: terminal.buffer.cursorX == 0));
  }

  bool get _aboutToReconnect => (state == SessionState.connecting && wasConnected) || reconnectIn == 1;

  Future<void> reconnected() {
    if (!_aboutToReconnect) return Future.value();
    final ended = Completer<void>();
    void look() {
      if (_aboutToReconnect) return;
      removeListener(look);
      ended.complete();
    }

    addListener(look);
    return ended.future;
  }

  void cancelReconnect() {
    if (!reconnecting) return;
    reconnection.stop();
    notifyListeners();
  }

  Future<SSHClient> _signIn(int run, SshConnector connector) async {
    final client = await connector.connect(
      target,
      promptHostKey: _hostKeyPromptIn(run),
      askLogin: _loginPromptIn(run, connector),
      askToSign: _signPromptIn(run),
      onClient: (client) => _opened(run, client),
      onBanner: (banner) => _showBanner(run, banner),
      log: connectionLog,
    );
    if (run != _run) throw const ConnectException(ConnectProblem.disconnected);
    return _client = _carrier = client;
  }

  Future<_Link> _openSsh(int run, SshConnector connector) async {
    final client = await _signIn(run, connector);
    final (width, height) = (terminal.viewWidth, terminal.viewHeight);
    final shell = _shell = await client.shell(
      pty: SSHPtyConfig(type: target.terminalType, width: width, height: height),
      environment: target.environment.isEmpty ? null : target.environment,
    );
    connectionLog.add(target.label, LogStep.shellOpen);
    return _Link(
      openedAt: (width, height),
      output: shell.stdout.cast<List<int>>(),
      write: shell.write,
      resize: shell.resizeTerminal,
      done: shell.done,
      close: shell.close,
    );
  }

  Future<_Link> _openContainer(int run, ContainerTab container) async {
    final (:origin, :command) = container;
    await origin.reconnected();
    if (run != _run) throw const ConnectException(ConnectProblem.disconnected);
    final client = _carrier = origin.client;
    if (client == null) throw const ConnectException(ConnectProblem.disconnected);
    final (width, height) = (terminal.viewWidth, terminal.viewHeight);
    final SSHSession shell;
    try {
      shell = await client.execute(
        command,
        pty: SSHPtyConfig(type: target.terminalType, width: width, height: height),
      );
    } on SSHChannelOpenError {
      throw const ConnectException(ConnectProblem.noFreeChannel);
    }
    if (origin.client != client) {
      shell.channel.destroy();
      throw const ConnectException(ConnectProblem.disconnected);
    }
    holdConnection(client);
    shell.done.whenComplete(() => releaseConnection(client)).ignore();
    _shell = shell;
    return _Link(
      openedAt: (width, height),
      output: shell.stdout.cast<List<int>>(),
      write: shell.write,
      resize: shell.resizeTerminal,
      done: shell.done,
      close: shell.channel.destroy,
    );
  }

  static const _moshAnswer = Duration(seconds: 10);

  Future<_Link> _openMosh(int run, SshConnector connector) async {
    if (target.jump != null || target.proxy != null || target.relay != null) {
      throw const ConnectException(ConnectProblem.moshIndirect);
    }
    final log = connectionLog;
    final client = await _signIn(run, connector);
    final address = (client.socket as WatchedSocket).address!;
    log.add(target.label, LogStep.moshStarting);
    final MoshServer server;
    try {
      server = await startMoshServer(client, command: target.moshCommand, environment: target.environment);
    } on MoshStartException catch (e) {
      if (run == _run) terminal.write(bannerText(e.output));
      throw ConnectException(switch (e.problem) {
        MoshStartProblem.missing => ConnectProblem.moshMissing,
        MoshStartProblem.failed => ConnectProblem.moshFailed,
      });
    }
    if (run != _run) throw const ConnectException(ConnectProblem.disconnected);
    log.add(target.label, LogStep.moshWaiting, 'UDP ${server.port}');
    final session = _mosh = MoshSession(terminal, address, server, onOutput: _wrote, onSilence: notifyListeners);
    await Future.any([session.ready, session.done]).timeout(_moshAnswer, onTimeout: () {});
    if (session.incompatible || !session.answered) {
      throw ConnectException(session.incompatible ? ConnectProblem.moshFailed : ConnectProblem.moshBlocked);
    }
    log.add(target.label, LogStep.shellOpen);
    return _Link(
      output: const Stream.empty(),
      write: session.write,
      resize: (width, height, _, _) => session.resize(width, height),
      done: session.done,
      close: session.close,
    );
  }

  void _showBanner(int run, String banner) {
    if (run == _run) terminal.write(bannerText(banner));
  }

  _Link _openLocal() {
    final shell = target.localShell!;
    final Pty pty;
    try {
      pty = Pty.start(
        shell.executable,
        arguments: shell.arguments,
        // The whole environment: Windows shells need far more than the
        // few variables flutter_pty copies on its own.
        environment: Platform.environment,
        workingDirectory: localHome(),
        columns: terminal.viewWidth,
        rows: terminal.viewHeight,
      );
    } catch (_) {
      throw const ConnectException(ConnectProblem.localShellFailed);
    }
    return _Link(
      openedAt: (terminal.viewWidth, terminal.viewHeight),
      output: pty.output.cast<List<int>>(),
      write: pty.write,
      resize: (width, height, _, _) => pty.resize(height, width),
      done: pty.exitCode,
      close: pty.kill,
    );
  }

  _Link _openSerial() {
    final line = openSerial(target.host, target.port, target.serial);
    return _Link(
      output: line.output.cast<List<int>>(),
      write: line.write,
      // A serial line has no window size to tell.
      resize: (_, _, _, _) {},
      done: line.done,
      close: line.close,
    );
  }

  Future<_Link> _openTelnet(int run, SshConnector connector) async {
    final socket = await connector.openSocket(
      target,
      promptHostKey: _hostKeyPromptIn(run),
      askLogin: _loginPromptIn(run, connector),
      askToSign: _signPromptIn(run),
      onClient: (client) => _opened(run, client),
      onBanner: (banner) => _showBanner(run, banner),
      log: connectionLog,
    );
    final telnet = TelnetChannel(
      socket,
      terminalType: target.terminalType.toUpperCase(),
      width: terminal.viewWidth,
      height: terminal.viewHeight,
      atPasswordPrompt: () => atPasswordPrompt,
    );
    return _Link(
      output: telnet.output.cast<List<int>>(),
      write: telnet.write,
      resize: (width, height, _, _) => telnet.resize(width, height),
      done: telnet.done,
      close: telnet.close,
    );
  }

  Future<void> _loadHistory(int run, SSHClient client) async {
    try {
      final opening = openChannelOn(client, () => client.execute(historyCommand));
      final out = await outputOf(opening, within: _longestLookup);
      if (run != _run || !readsServerHistory) return;
      _ranCommand = true;
      history = parseHistory(utf8.decode(out, allowMalformed: true));
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _detectOs(int run, SSHClient client) async {
    try {
      final out = await outputOf(client.execute(osCommand), within: _longestLookup);
      final found = parseOs(utf8.decode(out, allowMalformed: true));
      if (found == null || run != _run) return;
      os = found;
      onOsDetected?.call(found);
      notifyListeners();
    } catch (_) {}
  }

  void _outputArrived() {
    _startup?.outputArrived();
    final prompt = commandLine.awaitsPassword;
    final question = commandLine.asksYesOrNo;
    final login = commandLine.awaitsUsername;
    final changed = prompt != atPasswordPrompt || question != _atYesNoQuestion || login != _atLoginPrompt;
    atPasswordPrompt = prompt;
    _atYesNoQuestion = question;
    _atLoginPrompt = login;
    if (_running != null && commandLine.isAtPrompt) _finished();
    final echoed = _awaitsEcho && commandLine.echoes;
    if (changed || echoed || (autocomplete && line.line == null)) notifyListeners();
  }

  bool get offersPasswords => container == null && atPasswordPrompt && line.line == '';

  CommandDraft? get _draft => switch (panel?.draft) {
    final draft? when draft.isReady => draft,
    _ => null,
  };

  bool get draftHasSeveralLines => _draft?.hasSeveralLines ?? false;

  void complete(String command) {
    final draft = _draft;
    draft == null ? completeInShell(command) : draft.replace(withoutControlKeys(command));
  }

  void completeInShell(String command) {
    final line = withoutControlKeys(command.replaceAll(RegExp(r'[\t\r\n]+'), ' '));
    _replaceLine(line, whenUnknown: line);
  }

  void eraseTyped() => _replaceLine('', whenUnknown: '');

  void _replaceLine(String command, {required String whenUnknown}) {
    if (state != SessionState.connected) return;
    panel?.endWord();
    final input = commandLine.inputFor(command) ?? whenUnknown;
    _enterHere(input);
    for (final other in alsoTypedIn) {
      other._enterHere(other.commandLine.inputFor(command) ?? input);
    }
  }

  void _enterHere(String input) {
    if (state != SessionState.connected || input.isEmpty) return;
    _keyboard.fromApp(() => terminal.textInput(input));
  }

  void pasteHere(String text) {
    if (state != SessionState.connected) return;
    final draft = _draft;
    draft == null ? _keyboard.pasteHere(text) : draft.insert(text);
  }

  bool get takesPaste =>
      state == SessionState.connected && !atPasswordPrompt && (!_inFullScreen() || terminal.bracketedPasteMode);

  bool get runsPastedLines =>
      _draft == null &&
      (!terminal.bracketedPasteMode ||
          alsoTypedIn.any((other) => other.state == SessionState.connected && !other.terminal.bracketedPasteMode));

  void _receive(String data) {
    final link = _link;
    if (state != SessionState.connected || link == null) return;
    userActivity.ping();
    _followTyped(data);
    link.write(_keyboardBytes(data));
  }

  void _followTyped(String input) {
    final keys = withUsualKeys(input);
    _recorder.typed(keys, atPasswordPrompt: atPasswordPrompt);
    commandLine.feed(keys);
  }

  void fillPassword([String? saved]) {
    panel?.endWord();
    final password = saved ?? target.password;
    if (state != SessionState.connected || password == null) return;
    if (!commandLine.awaitsPassword || !offersPasswords) return;
    _typeSecretly(password, enter: true);
    atPasswordPrompt = false;
    notifyListeners();
  }

  void fillUsername() {
    panel?.endWord();
    final username = offeredUsername;
    if (state != SessionState.connected || username == null) return;
    _keyboard.fromApp(() => terminal.textInput('$username\r'));
    _atLoginPrompt = false;
    notifyListeners();
  }

  void typePassword(String password) {
    if (state != SessionState.connected) return;
    final draft = _draft;
    final typedBefore = draft == null ? '' : draft.takeSingleLine();
    if (typedBefore == null) return;
    _enterHere(typedBefore);
    if (!offersPasswords) {
      _passwordsInCommands.add(password);
      _readPasswords();
    }
    _lineWithPassword = line.number;
    _typeSecretly(password);
    _recorder.skipLine();
  }

  void _typeSecretly(String password, {bool enter = false}) {
    log?.hide([password]);
    _keyboard.fromApp(() => terminal.textInput(enter ? '$password\r' : password));
  }

  void run(String command) {
    if (state != SessionState.connected) return;
    final lines = command.replaceAll('\r\n', '\n').split('\n');
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    if (lines.isEmpty) return;
    _keyboard.fromApp(() => terminal.textInput('${lines.join('\r')}\r'));
  }

  void runTogether(String command) {
    for (final session in [this, ...alsoTypedIn]) {
      session.run(command);
    }
  }

  void paste(String text) {
    if (state != SessionState.connected) return;
    final draft = _draft;
    draft == null ? terminal.paste(text) : draft.insert(text);
  }

  String? get selectedText {
    final selection = controller.selection;
    return selection == null ? null : terminal.buffer.getText(selection);
  }

  void _close(ConnectProblem? why, {bool repeatable = true}) {
    if (state == SessionState.closed) return;
    final wasOpen = state == SessionState.connected;
    problem = why;
    failedToConnect = !wasOpen && why != null;
    state = SessionState.closed;
    terminal.onOutput = null;
    terminal.onResize = null;
    panel?.endWord();
    atPasswordPrompt = _atYesNoQuestion = _atLoginPrompt = false;
    _asking = false;
    modifiers.release();
    programTitle.value = null;
    _finished();
    _reportedFolder = null;
    _paths?.close();
    _paths = null;
    _values?.close();
    _values = null;
    _ranCommand = _awaitsEcho = false;
    commandLine.reset();
    _recorder.reset();
    final mosh = _mosh?..close();
    _mosh = null;
    if (wasOpen) {
      mosh?.leaveScreen();
      terminal.write(terminalModesReset);
      if (why != null) _mark(SessionMark.dropped);
    }
    if (mosh != null) _recorder = CommandRecorder(terminal, _ran);
    _closeClients();
    reconnection.lost(why, repeatable: repeatable);
    notifyListeners();
  }

  bool get inFullScreen => _inFullScreen();

  bool _inFullScreen() => _mosh?.inFullScreen ?? terminal.isUsingAltBuffer;

  void clear() {
    final link = _link;
    if (_mosh == null || link == null) return terminal.clearAll();
    if (!atPasswordPrompt) link.write(Uint8List.fromList(const [0x0c]));
  }

  Future<void> endMosh() async {
    final mosh = _mosh;
    if (mosh == null) return;
    disconnect();
    await mosh.released;
  }

  void _closeClients() {
    _closeUsage();
    final clients = [..._clients], main = _client;
    void close() {
      for (final client in clients) {
        client.close();
      }
    }

    _clients.clear();
    _client = null;
    main == null ? close() : closeWhenFree(main, close);
  }

  void _release() {
    _run++;
    _shell = null;
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _startup?.cancel();
    _startup = null;
    _link?.close();
    _link = null;
    _mosh?.close();
    _closeClients();
  }

  void disconnect() {
    problem = null;
    cancelReconnect();
    _release();
    _close(null);
  }

  @override
  void dispose() {
    _disposed = true;
    container?.origin
      ?.._containerTabs.remove(this)
      ..removeListener(notifyListeners);
    _vault?.removeListener(_readPasswords);
    disconnect();
    _connector?.knownHosts.release(this);
    unawaited(log?.close());
    modifiers.dispose();
    textSize.dispose();
    programTitle.dispose();
    super.dispose();
  }
}

/// What a session types into and reads from, whatever carries it.
class _Link {
  const _Link({
    required this.output,
    required this.write,
    required this.resize,
    required this.done,
    required this.close,
    this.openedAt,
  });

  final (int, int)? openedAt;
  final Stream<List<int>> output;
  final void Function(Uint8List data) write;
  final void Function(int width, int height, int pixelWidth, int pixelHeight) resize;
  final Future<void> done;
  final void Function() close;
}

class _KeyboardTerminal extends Terminal {
  _KeyboardTerminal({super.maxLines});

  bool _app = false;
  var _depth = 0;

  bool get receiving => _depth > 0;

  /// Input is being given by the user right now.
  bool get typing => _depth > 0 && !_app;

  T _typed<T>(T Function() input) {
    _depth++;
    try {
      return input();
    } finally {
      _depth--;
    }
  }

  void Function()? beforeAppInput;

  void fromApp(void Function() input) {
    beforeAppInput?.call();
    _app = true;
    try {
      input();
    } finally {
      _app = false;
    }
  }

  String? Function(Terminal terminal)? pressed;

  void Function(String? Function(Terminal terminal) encodedFor)? onReleased;

  @override
  bool keyInput(
    TerminalKey key, {
    bool shift = false,
    bool alt = false,
    bool ctrl = false,
    TerminalKeyAction action = TerminalKeyAction.press,
  }) {
    bool send() => super.keyInput(key, shift: shift, alt: alt, ctrl: ctrl, action: action);
    String? encodedFor(Terminal terminal) =>
        terminal.keyOutput(key, shift: shift, alt: alt, ctrl: ctrl, action: action);
    if (action == TerminalKeyAction.release) {
      onReleased?.call(encodedFor);
      return send();
    }
    pressed = encodedFor;
    try {
      return _typed(send);
    } finally {
      pressed = null;
    }
  }

  @override
  bool charInput(int charCode, {bool alt = false, bool ctrl = false}) =>
      _typed(() => super.charInput(charCode, alt: alt, ctrl: ctrl));

  @override
  void textInput(String text) => _typed(() => super.textInput(text));

  void Function(String text)? onPasted;

  void pasteHere(String text) => fromApp(() => _typed(() => super.paste(text)));

  @override
  void paste(String text) {
    pasteHere(text);
    onPasted?.call(text);
  }
}

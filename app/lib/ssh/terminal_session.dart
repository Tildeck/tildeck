import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_pty/flutter_pty.dart';
import 'package:flutter/foundation.dart';
import 'package:xterm/xterm.dart';

import '../activity.dart';
import '../local/local_shell.dart';
import '../terminal/session_log.dart';
import '../terminal/session_marks.dart';
import '../terminal/sticky_modifiers.dart';
import '../terminal/terminal_options.dart' show reconnectDelays;
import '../vault/models.dart' show HostTint;
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';
import 'autocomplete.dart';
import 'command_line.dart';
import 'command_recorder.dart';
import 'connection_log.dart';
import 'file_browser.dart';
import 'host_os.dart';
import 'known_hosts.dart';
import 'serial.dart';
import 'ssh_connector.dart';
import 'telnet.dart';

enum SessionState { connecting, connected, closed }

class TerminalSession extends ChangeNotifier {
  /// [scrollback] is how many lines stay above the screen.
  /// [openSerial] opens a serial target's port.
  TerminalSession(this.target, {int scrollback = 10000, this.openSerial = openSerialPort}) {
    terminal = _keyboard = _KeyboardTerminal(maxLines: scrollback);
    controller = TerminalController();
    _recorder = CommandRecorder(terminal, _ran);
    terminal.onTitleChange = _titled;
  }

  ConnectionTarget target;

  Vault? vault;

  bool autoReconnect = true;

  String Function(SessionMark mark)? markText;

  final SerialOpener openSerial;
  late final Terminal terminal;
  late final _KeyboardTerminal _keyboard;

  /// Told what the user types or pastes here (not what the app sends, such
  /// as a saved password), to send it to other sessions too.
  void Function(String data)? onTyped;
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

  /// Whether [displayName] is the address, which reads left to right.
  bool get namedByAddress => title == null && hostName == null;

  /// The server's own command history, for suggestions; read over a
  /// separate exec channel after connecting, and never stored.
  List<String> history = const [];

  /// Whether to read the history and follow typing for suggestions.
  bool autocomplete = true;

  /// The line being typed, followed in memory to filter suggestions.
  final line = LineTracker();
  late final commandLine = CommandLine(terminal, line);

  final modifiers = StickyModifiers();

  final textSize = ValueNotifier<double?>(null);

  final programTitle = ValueNotifier<String?>(null);

  static const _maxTitle = 200;

  void _titled(String title) {
    final plain = title.replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]'), '').trim();
    programTitle.value = plain.isEmpty ? null : String.fromCharCodes(plain.runes.take(_maxTitle));
  }

  void followTyping(bool on) {
    if (autocomplete == on) return;
    autocomplete = on;
    final client = _client;
    if (on && history.isEmpty && client != null && state == SessionState.connected) {
      unawaited(_loadHistory(_run, client));
    }
    notifyListeners();
  }

  final commands = <String>[];
  late final CommandRecorder _recorder;

  void Function(String command)? onCommand;

  String? runOnce;

  void Function()? focusTerminal;

  void _ran(String command) {
    commands
      ..remove(command)
      ..add(command);
    if (commands.length > 200) commands.removeAt(0);
    onCommand?.call(command);
    notifyListeners();
  }

  /// The cursor's line asks for a password.
  bool atPasswordPrompt = false;

  void rename(String? name) {
    final trimmed = name?.trim();
    title = trimmed == null || trimmed.isEmpty ? null : trimmed;
    notifyListeners();
  }

  ConnectProblem? problem;

  /// The session reached the shell once: a later end is a drop, not a
  /// failure to connect.
  bool wasConnected = false;

  bool failedToConnect = false;

  int reconnectAttempt = 0;

  int? reconnectIn;
  Timer? _reconnectTimer;

  bool get reconnecting => reconnectIn != null;

  bool unread = false;

  bool _shown = true;
  set shown(bool value) {
    _shown = value;
    if (!value || !unread) return;
    unread = false;
    notifyListeners();
  }

  bool _asking = false;

  bool get waitsForUser => _asking || (state == SessionState.connected && atPasswordPrompt);

  SshConnector? _connector;
  late HostKeyPrompt _promptHostKey;

  int _run = 0;

  final _clients = <SSHClient>[];

  final _guests = <Object>{};

  void share(Object guest) => _guests.add(guest);

  void unshare(Object guest) {
    _guests.remove(guest);
    if (_guests.isEmpty && state == SessionState.closed) _closeClients();
  }

  SSHClient? get client => _client;

  bool get connectionOpen => _client != null && !_client!.isClosed;

  SSHSession? _shell;

  /// The jump host [problem] happened at, when not the target itself.
  String? problemVia;

  ConnectionLog connectionLog = ConnectionLog();

  SSHClient? _client;
  _Link? _link;

  /// Where the output is saved, when the user turned logs on.
  SessionLog? log;
  final _subscriptions = <StreamSubscription<String>>[];

  /// The session's bytes as text, in the host's charset.
  Stream<String> _decode(Stream<List<int>> bytes) => switch (target.charset) {
    TerminalCharset.utf8 => bytes.transform(const Utf8Decoder(allowMalformed: true)),
    TerminalCharset.latin1 => bytes.map(latin1.decode),
  };

  /// Text as the host's charset; a character Latin-1 lacks is sent as ?.
  Uint8List _encode(String text) => switch (target.charset) {
    TerminalCharset.utf8 => utf8.encode(text),
    TerminalCharset.latin1 => Uint8List.fromList([for (final c in text.runes) c > 0xff ? 0x3f : c]),
  };

  /// Files and the server's history come over SSH only.
  bool get isSsh => target.protocol == ConnectionProtocol.ssh;

  Future<void> start(SshConnector connector, HostKeyPrompt promptHostKey) {
    _connector = connector;
    _promptHostKey = promptHostKey;
    return state == SessionState.closed ? Future.value() : _connect(connector);
  }

  Future<void> reconnect([ConnectionTarget? next]) async {
    final connector = _connector;
    if (connector == null) return;
    if (next != null) target = next;
    reconnectAttempt = 0;
    _release();
    _close(null);
    await _connect(connector);
  }

  Future<void> _connect(SshConnector connector) async {
    final run = ++_run;
    connector.knownHosts.hold(this, target.addresses);
    _reconnectTimer?.cancel();
    reconnectIn = null;
    problem = null;
    problemVia = null;
    failedToConnect = false;
    connectionLog = ConnectionLog();
    state = SessionState.connecting;
    notifyListeners();
    try {
      final link = await switch (target.protocol) {
        ConnectionProtocol.ssh => _openSsh(run, connector),
        ConnectionProtocol.telnet => _openTelnet(run, connector),
        ConnectionProtocol.local => Future.sync(_openLocal),
        ConnectionProtocol.serial => Future.sync(_openSerial),
      };
      if (run != _run) return link.close();
      _link = link;
      if (wasConnected) _mark(SessionMark.reconnected);

      _subscriptions.add(
        _decode(link.output).listen((data) {
          terminal.write(data);
          log?.add(data);
          _recorder.written();
          _outputArrived();
          if (_shown || unread) return;
          unread = true;
          notifyListeners();
        }),
      );
      terminal.onOutput = (data) {
        userActivity.ping();
        final input = _keyboard.typing ? modifiers.applyTo(data) : data;
        if (_keyboard.receiving) {
          _recorder.typed(input, atPasswordPrompt: atPasswordPrompt);
          commandLine.feed(input);
          if (autocomplete || atPasswordPrompt) notifyListeners();
        }
        link.write(_encode(input));
        if (_keyboard.typing) onTyped?.call(input);
      };
      terminal.onResize = (width, height, pixelWidth, pixelHeight) {
        link.resize(width, height, pixelWidth, pixelHeight);
        scheduleMicrotask(() {
          if (run == _run) notifyListeners();
        });
      };

      state = SessionState.connected;
      wasConnected = true;
      reconnectAttempt = 0;
      notifyListeners();
      final client = _client;
      if (autocomplete && client != null) unawaited(_loadHistory(run, client));
      if (onOsDetected != null && client != null) unawaited(_detectOs(run, client));
      final command = runOnce ?? target.startupCommand;
      runOnce = null;
      if (command != null && command.trim().isNotEmpty) this.run(command);

      await link.done;
      if (run != _run) return;
      final shell = _shell;
      final dropped = shell != null
          ? shell.exitCode == null && shell.exitSignal == null
          : target.protocol == ConnectionProtocol.serial;
      _close(dropped ? ConnectProblem.disconnected : null);
    } on ConnectException catch (e) {
      if (run != _run) return;
      problemVia = e.via;
      _close(e.problem);
    } catch (e) {
      if (run != _run) return;
      if (state == SessionState.connecting) connectionLog.fail(target.label, ConnectProblem.disconnected, '$e');
      _close(ConnectProblem.disconnected);
    }
  }

  Future<T> _question<T>(int run, T declined, Future<T> Function() ask) async {
    await vault?.whenUnlocked();
    if (run != _run || state != SessionState.connecting) return declined;
    _asking = true;
    notifyListeners();
    try {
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

  void _opened(int run, SSHClient client) => run == _run ? _clients.add(client) : client.close();

  void _mark(SessionMark mark) {
    final text = markText?.call(mark);
    if (text != null) terminal.write(markLine(mark, text, atLineStart: terminal.buffer.cursorX == 0));
  }

  void _maybeReconnect() {
    final transient =
        problem == ConnectProblem.disconnected ||
        problem == ConnectProblem.unreachable ||
        problem == ConnectProblem.timeout ||
        problem == ConnectProblem.serialFailed;
    final connector = _connector;
    if (!autoReconnect || !wasConnected || !transient || connector == null) return;
    if (reconnectAttempt >= reconnectDelays.length) return;
    reconnectIn = reconnectDelays[reconnectAttempt++].inSeconds;
    _reconnectTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      reconnectIn = reconnectIn! - 1;
      if (reconnectIn! > 0) return notifyListeners();
      _release();
      unawaited(_connect(connector));
    });
  }

  void cancelReconnect() {
    if (!reconnecting) return;
    _reconnectTimer?.cancel();
    reconnectIn = null;
    notifyListeners();
  }

  Future<_Link> _openSsh(int run, SshConnector connector) async {
    final log = connectionLog;
    final client = await connector.connect(
      target,
      promptHostKey: _hostKeyPromptIn(run),
      askLogin: _loginPromptIn(run, connector),
      onClient: (client) => _opened(run, client),
      onBanner: (banner) => _showBanner(run, banner),
      log: log,
    );
    if (run != _run) throw const ConnectException(ConnectProblem.disconnected);
    _client = client;
    final shell = _shell = await client.shell(
      pty: SSHPtyConfig(type: target.terminalType, width: terminal.viewWidth, height: terminal.viewHeight),
      environment: target.environment.isEmpty ? null : target.environment,
    );
    log.add(target.label, LogStep.shellOpen);
    return _Link(
      output: shell.stdout.cast<List<int>>(),
      write: shell.write,
      resize: shell.resizeTerminal,
      done: shell.done,
      close: shell.close,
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
      output: pty.output.cast<List<int>>(),
      write: pty.write,
      resize: (width, height, _, _) => pty.resize(height, width),
      done: pty.exitCode,
      close: pty.kill,
    );
  }

  _Link _openSerial() {
    final line = openSerial(target.host, target.port);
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
      onClient: (client) => _opened(run, client),
      onBanner: (banner) => _showBanner(run, banner),
      log: connectionLog,
    );
    final telnet = TelnetChannel(
      socket,
      terminalType: target.terminalType.toUpperCase(),
      width: terminal.viewWidth,
      height: terminal.viewHeight,
    );
    return _Link(
      output: telnet.output.cast<List<int>>(),
      write: telnet.write,
      resize: (width, height, _, _) => telnet.resize(width, height),
      done: telnet.done,
      close: telnet.close,
    );
  }

  Future<SftpClient> openSftp() async {
    final client = _client;
    if (client == null || client.isClosed) {
      throw const FileProblemException(FileProblem.disconnected);
    }
    return client.sftp();
  }

  Future<void> _loadHistory(int run, SSHClient client) async {
    try {
      final out = await client.run(historyCommand, stderr: false).timeout(const Duration(seconds: 8));
      if (run != _run) return;
      history = parseHistory(utf8.decode(out, allowMalformed: true));
      notifyListeners();
    } catch (_) {
      // A server that refuses exec channels, or no history: no suggestions.
    }
  }

  Future<void> _detectOs(int run, SSHClient client) async {
    try {
      final out = await client.run(osCommand, stderr: false).timeout(const Duration(seconds: 8));
      final found = parseOs(utf8.decode(out, allowMalformed: true));
      if (found == null || run != _run) return;
      os = found;
      onOsDetected?.call(found);
      notifyListeners();
    } catch (_) {
      // A server that refuses exec channels keeps the plain mark.
    }
  }

  void _outputArrived() {
    final prompt = commandLine.awaitsPassword;
    final changed = prompt != atPasswordPrompt;
    atPasswordPrompt = prompt;
    if (changed || (autocomplete && line.line == null)) notifyListeners();
  }

  bool get offersPasswords => atPasswordPrompt && line.line == '';

  void complete(String command) {
    if (state != SessionState.connected) return;
    final input = commandLine.inputFor(command) ?? command;
    _keyboard.fromApp(() => terminal.textInput(input));
  }

  void eraseTyped() {
    final input = commandLine.inputFor('');
    if (state == SessionState.connected && input != null) _keyboard.fromApp(() => terminal.textInput(input));
  }

  /// Takes [data] as if typed here: what another session broadcast.
  void receive(String data) {
    final link = _link;
    if (state != SessionState.connected || link == null) return;
    userActivity.ping();
    commandLine.feed(data);
    _recorder.typed(data, atPasswordPrompt: atPasswordPrompt);
    link.write(_encode(data));
  }

  void fillPassword([String? saved]) {
    final password = saved ?? target.password;
    if (state != SessionState.connected || password == null) return;
    if (!commandLine.awaitsPassword || !offersPasswords) return;
    _keyboard.fromApp(() => terminal.textInput('$password\r'));
    atPasswordPrompt = false;
    notifyListeners();
  }

  /// Runs a snippet: each line is sent as typed and followed by Enter.
  void run(String command) {
    if (state != SessionState.connected) return;
    final lines = command.replaceAll('\r\n', '\n').split('\n');
    while (lines.isNotEmpty && lines.last.trim().isEmpty) {
      lines.removeLast();
    }
    if (lines.isEmpty) return;
    _keyboard.fromApp(() => terminal.textInput('${lines.join('\r')}\r'));
  }

  /// Text typed or pasted by the user, sent as if from the keyboard.
  void paste(String text) {
    if (state == SessionState.connected) terminal.paste(text);
  }

  /// The selected text, for copying.
  String? get selectedText {
    final selection = controller.selection;
    return selection == null ? null : terminal.buffer.getText(selection);
  }

  void _close(ConnectProblem? why) {
    if (state == SessionState.closed) return;
    final wasOpen = state == SessionState.connected;
    problem = why;
    failedToConnect = !wasOpen && why != null;
    state = SessionState.closed;
    terminal.onOutput = null;
    terminal.onResize = null;
    atPasswordPrompt = false;
    _asking = false;
    modifiers.release();
    programTitle.value = null;
    commandLine.reset();
    _recorder.reset();
    if (wasOpen) {
      terminal.write(terminalModesReset);
      if (why != null) _mark(SessionMark.dropped);
    }
    if (_guests.isEmpty) _closeClients();
    _maybeReconnect();
    notifyListeners();
  }

  void _closeClients() {
    for (final client in _clients) {
      client.close();
    }
    _clients.clear();
    _client = null;
  }

  void _release() {
    _run++;
    _shell = null;
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _link?.close();
    _link = null;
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
    if (_guests.isEmpty) {
      disconnect();
    } else {
      cancelReconnect();
      _run++;
      _link?.close();
      _close(null);
    }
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
  });

  final Stream<List<int>> output;
  final void Function(Uint8List data) write;
  final void Function(int width, int height, int pixelWidth, int pixelHeight) resize;
  final Future<void> done;
  final void Function() close;
}

/// A terminal that knows whether its input comes from the keyboard: typed
/// or pasted by the user, not the terminal's own replies to the program
/// (cursor position, mouse reports) or text the app sends.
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

  void fromApp(void Function() input) {
    _app = true;
    try {
      input();
    } finally {
      _app = false;
    }
  }

  @override
  bool keyInput(TerminalKey key, {bool shift = false, bool alt = false, bool ctrl = false}) =>
      _typed(() => super.keyInput(key, shift: shift, alt: alt, ctrl: ctrl));

  @override
  bool charInput(int charCode, {bool alt = false, bool ctrl = false}) =>
      _typed(() => super.charInput(charCode, alt: alt, ctrl: ctrl));

  @override
  void textInput(String text) => _typed(() => super.textInput(text));

  @override
  void paste(String text) => _typed(() => super.paste(text));
}

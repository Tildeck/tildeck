import 'dart:async';
import 'dart:convert';

import 'package:dartssh2/dartssh2.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/l10n/app_localizations.dart';
import 'package:tildeck/platform/open_link.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/serial.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/terminal/terminal_options.dart';
import 'package:tildeck/theme.dart';
import 'package:tildeck/ui/terminal_panel.dart';
import 'package:tildeck/vault/models.dart';
import 'package:xterm/xterm.dart';

class SshLikeSession extends TerminalSession {
  SshLikeSession(super.target, {super.openSerial});

  String? folder;
  SSHClient? commandsOn;

  @override
  bool get isSsh => true;

  @override
  SSHClient? get client => commandsOn;

  @override
  String? get reportedFolder => folder;
}

class FakeCommands extends Fake implements SSHClient {
  FakeCommands(this.answer);

  final String answer;
  var ran = 0;

  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    SSHX11Config? x11,
    Map<String, String>? environment,
  }) async {
    ran++;
    return _Answered(answer);
  }
}

class _Answered extends Fake implements SSHSession {
  _Answered(this.answer);

  final String answer;

  @override
  Stream<Uint8List> get stdout => Stream.value(utf8.encode(answer));

  @override
  Stream<Uint8List> get stderr => const Stream.empty();

  @override
  StreamSink<Uint8List> get stdin => StreamController<Uint8List>()..stream.listen((_) {});

  @override
  void write(Uint8List data) {}

  @override
  SSHChannel get channel => _Channel();
}

class _Channel extends Fake implements SSHChannel {
  @override
  void destroy() {}
}

class FakeShell {
  FakeShell({String? password, String username = 'ops', this.prompt = r'ops@web:~$ ', bool ssh = false}) {
    session = (ssh ? SshLikeSession.new : TerminalSession.new)(
      ConnectionTarget(
        host: 'COM3',
        port: 9600,
        username: username,
        password: password,
        protocol: ConnectionProtocol.serial,
      ),
      openSerial: (_, _, _) => SerialLine(output: _output.stream, write: _received, done: _done.future, close: _close),
    );
  }

  final String prompt;
  late final TerminalSession session;
  final _output = StreamController<Uint8List>();
  final _done = Completer<void>();
  final _sent = StringBuffer();
  final commands = <String>[];
  var _line = '';
  bool echoes = true;

  String get sent => _sent.toString();
  String get line => _line;

  void _close() {
    if (!_done.isCompleted) _done.complete();
  }

  void hangUp() => _close();

  void forget() => _sent.clear();

  void print(String text) => _output.add(utf8.encode(text));

  void _received(List<int> data) {
    final text = utf8.decode(data);
    _sent.write(text);
    if (!echoes) return;
    for (final character in text.split('')) {
      switch (character) {
        case '\r' || '\n':
          commands.add(_line);
          _line = '';
          print('\r\n$prompt');
        case '\x7f':
          if (_line.isEmpty) continue;
          _line = _line.substring(0, _line.length - 1);
          print('\b \b');
        case _ when character.codeUnitAt(0) >= 0x20:
          _line += character;
          print(character);
      }
    }
  }

  void showLine(String line) {
    print('\r\x1b[K$prompt$line');
    _line = line;
  }

  Future<void> open(WidgetTester tester) async {
    unawaited(
      session.start(
        SshConnector(knownHosts: MemoryKnownHosts()),
        ({required target, required presented, required status, previous}) async => false,
      ),
    );
    addTearDown(session.dispose);
    await tester.pump();
    print(prompt);
    await tester.pump();
  }
}

class FakeClipboard {
  FakeClipboard(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return text == null ? null : {'text': text};
      if (call.method == 'Clipboard.setData') copied.add(text = (call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
  }

  String? text;
  final copied = <String>[];
}

void screenSize(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

const phoneSize = Size(360, 740);

Future<void> showPanel(
  WidgetTester tester,
  FakeShell shell, {
  bool phone = false,
  TerminalOptions options = const TerminalOptions(),
  double fontSize = 14,
  List<SnippetEntry> snippets = const [],
  List<IdentityEntry> identities = const [],
  List<String> Function()? savedCommands,
  OpenLink openLink = openLinkOutside,
  VoidCallback? onAttach,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark),
      locale: const Locale('en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: Scaffold(
        body: TerminalPanel(
          session: shell.session,
          showKeyBar: phone,
          onReconnect: () {},
          options: options,
          fontSize: fontSize,
          snippets: snippets,
          identities: identities,
          savedCommands: savedCommands,
          openLink: openLink,
          onAttach: onAttach,
        ),
      ),
    ),
  );
  await tester.pump();
  if (shell.session.state == SessionState.connecting) await shell.open(tester);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key, {bool ctrl = false, bool shift = false}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

TerminalViewState terminalView(WidgetTester tester) => tester.state<TerminalViewState>(find.byType(TerminalView));

Offset cellAt(WidgetTester tester, int column, int row) {
  final render = terminalView(tester).renderTerminal;
  return render.localToGlobal(
    render.getOffset(CellOffset(column, row)) + Offset(render.cellSize.width / 2, render.lineHeight / 2),
  );
}

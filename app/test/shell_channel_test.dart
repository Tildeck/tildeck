// ignore_for_file: implementation_imports
import 'dart:async';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

import 'fake_line.dart' show refuseHostKey;
import 'shell_harness.dart' show FakeConnection;

class ShellClient extends SSHClient {
  ShellClient() : super(FakeConnection(), username: 'ops', keepAliveInterval: null);

  final answered = Completer<void>();
  Object? refusal;
  final sent = <SSHMessage>[];
  late final server = SSHChannelController(
    localId: 0,
    localMaximumPacketSize: 32768,
    localInitialWindowSize: 2 << 20,
    remoteId: 0,
    remoteInitialWindowSize: 2 << 20,
    remoteMaximumPacketSize: 32768,
    sendMessage: sent.add,
  );

  @override
  Future<SSHSession> shell({
    SSHPtyConfig? pty = const SSHPtyConfig(),
    Map<String, String>? environment,
    SSHX11Config? x11,
  }) async {
    await answered.future;
    if (refusal case final refusal?) throw refusal;
    return SSHSession(server.channel);
  }
}

class ShellConnector extends SshConnector {
  ShellConnector() : super(knownHosts: MemoryKnownHosts());

  final clients = <ShellClient>[];
  var asksForCode = false;
  var asksForPassword = false;

  @override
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
    final client = ShellClient();
    clients.add(client);
    onClient?.call(client);
    if (asksForCode) {
      await askLogin!(target: target, name: '', instruction: '', prompts: const []);
      throw const ConnectException(ConnectProblem.disconnected, null, null, false);
    }
    if (asksForPassword) log!.add(target.label, LogStep.tryQuestions);
    return client;
  }
}

void main() {
  late ShellConnector connector;
  late TerminalSession session;

  Future<void> start(WidgetTester tester) async {
    connector = ShellConnector();
    session = TerminalSession(const ConnectionTarget(host: 'switch', username: 'admin'))..readsServerHistory = false;
    unawaited(session.start(connector, refuseHostKey));
    await tester.pump();
  }

  Future<void> end(WidgetTester tester) async {
    session.dispose();
    await tester.pump(const Duration(seconds: 30));
  }

  testWidgets('logging out of a server that sends no exit status is not a drop', (tester) async {
    await start(tester);
    connector.clients.single.answered.complete();
    await tester.pump();
    expect(session.state, SessionState.connected);
    connector.clients.single.server
      ..handleMessage(SSH_Message_Channel_EOF(recipientChannel: 0))
      ..handleMessage(SSH_Message_Channel_Close(recipientChannel: 0));
    await tester.pump();
    expect((session.state, session.problem, session.reconnecting), (SessionState.closed, null, false));
    await end(tester);
    expect(connector.clients, hasLength(1));
  });

  testWidgets('a code the user was asked for while reconnecting is not asked for again and again', (tester) async {
    var asked = 0;
    await start(tester);
    connector.askLogin = ({required target, required name, required instruction, required prompts}) async {
      asked++;
      return null;
    };
    connector.clients.single.answered.complete();
    await tester.pump();
    connector
      ..asksForCode = true
      ..clients.single.close();
    connector.clients.single.server.handleMessage(SSH_Message_Channel_Close(recipientChannel: 0));
    await tester.pump();
    expect(session.reconnecting, isTrue);
    await tester.pump(const Duration(minutes: 5));
    expect((asked, session.reconnecting, connector.clients.length), (1, false, 2));
    await end(tester);
  });

  Future<void> reconnecting(WidgetTester tester, {bool asksForPassword = false}) async {
    await start(tester);
    connector.asksForPassword = asksForPassword;
    connector.clients.single.answered.complete();
    await tester.pump();
    connector.clients.single
      ..close()
      ..server.handleMessage(SSH_Message_Channel_Close(recipientChannel: 0));
    await tester.pump(const Duration(seconds: 2));
    expect(connector.clients, hasLength(2));
  }

  for (final (what, refusal) in [
    ('a terminal', SSHChannelRequestError('Failed to start shell')),
    ('another channel', SSHChannelOpenError(1, 'administratively prohibited')),
  ]) {
    for (final hangsUp in [false, true]) {
      testWidgets('a server that refuses $what after the sign-in${hangsUp ? ' and hangs up' : ''} is not tried again', (
        tester,
      ) async {
        await reconnecting(tester);
        connector.clients.last
          ..refusal = refusal
          ..answered.complete();
        if (hangsUp) connector.clients.last.close();
        await tester.pump(const Duration(minutes: 5));
        expect((session.state, session.reconnecting, connector.clients.length), (SessionState.closed, false, 2));
        await end(tester);
      });
    }
  }

  for (final asksForPassword in [false, true]) {
    testWidgets('a connection lost while the shell opens is ${asksForPassword ? 'not ' : ''}tried again when the '
        'server took the password ${asksForPassword ? 'as the answer to a question' : 'as it is saved'}', (
      tester,
    ) async {
      await reconnecting(tester, asksForPassword: asksForPassword);
      connector.clients.last
        ..refusal = SSHStateError('SSH connection closed')
        ..close()
        ..answered.complete();
      await tester.pump();
      expect(session.reconnecting, !asksForPassword);
      await end(tester);
    });
  }

  testWidgets('a terminal resized while the shell opens tells the server its size', (tester) async {
    await start(tester);
    session.terminal.resize(120, 40);
    connector.clients.single.answered.complete();
    await tester.pump();
    expect(session.state, SessionState.connected);
    final sizes = [
      for (final request in connector.clients.single.sent.whereType<SSH_Message_Channel_Request>())
        (request.termWidth, request.termHeight),
    ];
    expect(sizes, [(120, 40)]);
    await end(tester);
  });
}

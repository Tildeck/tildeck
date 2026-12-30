// ignore_for_file: implementation_imports
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:dartssh2/src/message/msg_channel.dart';
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dartssh2/src/ssh_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/limited_output.dart';
import 'package:tildeck/ssh/server_monitor.dart';
import 'package:tildeck/ssh/server_usage.dart';

import 'shell_harness.dart' show FakeConnection;

class _Channel {
  final sent = <SSHMessage>[];
  late final controller = SSHChannelController(
    localId: 0,
    localMaximumPacketSize: 32768,
    localInitialWindowSize: 2 << 20,
    remoteId: 0,
    remoteInitialWindowSize: 2 << 20,
    remoteMaximumPacketSize: 32768,
    sendMessage: sent.add,
  );
  late final session = SSHSession(controller.channel);

  bool get closed => sent.any((message) => message is SSH_Message_Channel_Close);

  void answer(List<int> bytes) =>
      controller.handleMessage(SSH_Message_Channel_Data(recipientChannel: 0, data: Uint8List.fromList(bytes)));

  Future<void> answerWithoutEnd(int most) async {
    final piece = Uint8List(32 * 1024)..fillRange(0, 32 * 1024, 0x61);
    for (var sent = 0; sent < most && !closed; sent += piece.length) {
      answer(piece);
      await pumpEventQueue(times: 2);
    }
  }

  void end() => controller.handleMessage(SSH_Message_Channel_Close(recipientChannel: 0));
}

class _Client extends SSHClient {
  _Client(this.channel) : super(FakeConnection(), username: 'ops', keepAliveInterval: null);

  final _Channel channel;

  @override
  Future<SSHSession> execute(
    String command, {
    SSHPtyConfig? pty,
    Map<String, String>? environment,
    SSHX11Config? x11,
  }) async => channel.session;
}

void main() {
  const soon = Duration(milliseconds: 50);
  late _Channel channel;
  setUp(() => channel = _Channel());

  test('the output of a command is read to its end, and its channel is closed', () async {
    final output = outputOf(Future.value(channel.session), within: const Duration(seconds: 5));
    channel
      ..answer(utf8.encode('one '))
      ..answer(utf8.encode('two'))
      ..end();
    expect(utf8.decode(await output), 'one two');
    expect(channel.closed, isTrue);
  });

  for (final input in ['', 'a line']) {
    test('a command that reads "$input" is told where its input ends', () async {
      final output = outputOf(
        Future.value(channel.session),
        within: const Duration(seconds: 5),
        input: utf8.encode(input),
      );
      await pumpEventQueue();
      final sent = [for (final message in channel.sent.whereType<SSH_Message_Channel_Data>()) ...message.data];
      expect(utf8.decode(sent), input);
      expect(channel.sent.whereType<SSH_Message_Channel_EOF>(), hasLength(1));
      channel.end();
      await output;
    });
  }

  test('a command that never stops writing is given up at the limit', () async {
    const limit = 256 * 1024;
    final output = expectLater(
      outputOf(Future.value(channel.session), within: const Duration(seconds: 30), atMost: limit),
      throwsA(isA<TooMuchOutput>()),
    );
    await channel.answerWithoutEnd(limit * 4);
    expect(channel.closed, isTrue);
    await output;
  });

  test('a command that does not end in time leaves no open channel behind', () async {
    await expectLater(outputOf(Future.value(channel.session), within: soon), throwsA(isA<TimeoutException>()));
    expect(channel.closed, isTrue);
  });

  test('waiting for a channel counts too, and a channel that comes late is closed', () async {
    final opening = Completer<SSHSession>();
    await expectLater(outputOf(opening.future, within: soon), throwsA(isA<TimeoutException>()));
    opening.complete(channel.session);
    await pumpEventQueue();
    expect(channel.closed, isTrue);
  });

  test('server usage ends when an answer passes the limit, also on one endless line', () async {
    final opening = SshUsageSource.open(_Client(channel), givesWay: false);
    await pumpEventQueue();
    channel.answer(utf8.encode('$usageReady 4096\n'));
    final source = (await opening)!;
    final asked = expectLater(source.ask('totals'), throwsA(isA<UsageEnded>()));
    await pumpEventQueue();
    await channel.answerWithoutEnd(mostCommandOutput * 2);
    expect(channel.closed, isTrue);
    await asked;
    await expectLater(source.ask('totals'), throwsA(isA<UsageEnded>()));
  });
}

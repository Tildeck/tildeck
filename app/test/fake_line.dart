import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/serial.dart';
import 'package:tildeck/ssh/serial_settings.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';

const serialTarget = ConnectionTarget(host: 'COM3', port: 9600, username: '', protocol: ConnectionProtocol.serial);

Future<bool> refuseHostKey({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => false;

class FakeLines {
  final opened = <FakeOpenLine>[];
  ConnectProblem? failure;
  var attempts = 0;

  SerialLine open(String port, int baudRate, SerialSettings settings) {
    attempts++;
    if (failure case final problem?) throw ConnectException(problem);
    final line = FakeOpenLine();
    opened.add(line);
    return SerialLine(
      output: line._output.stream,
      write: line._typed.addAll,
      done: line._done.future,
      close: line.drop,
    );
  }

  var clock = DateTime.utc(2026);

  TerminalSession session({ConnectionTarget target = serialTarget}) =>
      TerminalSession(target, openSerial: open, now: () => clock);
}

class FakeOpenLine {
  final _output = StreamController<Uint8List>();
  final _typed = <int>[];
  final _done = Completer<void>();

  void send(String text) => _output.add(utf8.encode(text));
  String get typed => utf8.decode(_typed);
  bool get closed => _done.isCompleted;
  void drop() {
    if (!closed) _done.complete();
  }
}

SshConnector offlineConnector() => SshConnector(knownHosts: MemoryKnownHosts());

String screenOf(TerminalSession session) => session.terminal.buffer.getText();

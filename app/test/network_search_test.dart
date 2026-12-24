import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/discovery/dns_message.dart';
import 'package:tildeck/discovery/network_search.dart';

void _number(BytesBuilder out, int value) => out.add([value >> 8 & 0xff, value & 0xff]);

void _name(BytesBuilder out, String name) {
  for (final label in name.split('.')) {
    out
      ..addByte(label.length)
      ..add(label.codeUnits);
  }
  out.addByte(0);
}

Uint8List answer(List<(String name, DnsType type, List<int> data)> records) {
  final out = BytesBuilder();
  for (final value in [0, 0x8400, 0, records.length, 0, 0]) {
    _number(out, value);
  }
  for (final (name, type, data) in records) {
    _name(out, name);
    _number(out, type.code);
    _number(out, 1);
    out.add([0, 0, 0, 10]);
    _number(out, data.length);
    out.add(data);
  }
  return out.takeBytes();
}

List<int> pointer(String name) {
  final out = BytesBuilder();
  _name(out, name);
  return out.takeBytes();
}

List<int> service(int port, String target) {
  final out = BytesBuilder()..add([0, 0, 0, 0]);
  _number(out, port);
  _name(out, target);
  return out.takeBytes();
}

Future<ServerSocket> listen(String address, String greeting, {int port = 0, Duration wait = Duration.zero}) async {
  final server = await ServerSocket.bind(address, port);
  server.listen((client) async {
    client.done.ignore();
    await Future<void>.delayed(wait);
    client.write(greeting);
    client.listen((_) {}, onError: (Object _) {}, onDone: client.destroy);
  });
  addTearDown(server.close);
  return server;
}

void main() {
  final loopback = LocalNetwork(interface: 'lo', address: InternetAddress('127.0.0.1'));

  test('a question is written and answers are read, with names that point back into the message', () {
    expect(dnsQuery(0x0102, [('_ssh._tcp.local', DnsType.ptr)]), [
      ...[1, 2, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0],
      ...[4, ...'_ssh'.codeUnits, 4, ...'_tcp'.codeUnits, 5, ...'local'.codeUnits, 0],
      ...[0, 12, 0, 1],
    ]);
    final message = answer([
      ('box.local', DnsType.a, [192, 168, 1, 7]),
    ]);
    final compressed = Uint8List.fromList([
      ...message.sublist(0, 7),
      2,
      ...message.sublist(8),
      ...[0xc0, 12, 0, 33, 0, 1, 0, 0, 0, 10, 0, 8, 0, 0, 0, 0, 0x08, 0xae, 0xc0, 12],
    ]);
    final [address, server] = dnsRecords(compressed);
    expect((address.name, address.target), ('box.local', '192.168.1.7'));
    expect((server.name, server.port, server.target), ('box.local', 2222, 'box.local'));
  });

  test('broken messages are read as far as they make sense', () {
    final endless = Uint8List.fromList([0, 0, 0x84, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0xc0, 12, 0, 1]);
    expect(dnsRecords(endless), isEmpty);
    expect(dnsRecords(Uint8List(3)), isEmpty);
    final whole = answer([
      ('a.local', DnsType.a, [10, 0, 0, 1]),
      ('b.local', DnsType.a, [10, 0, 0, 2]),
    ]);
    expect(dnsRecords(whole.sublist(0, whole.length - 3)).map((r) => r.name), ['a.local']);
  });

  test('only private networks of the device are offered, real cards before virtual ones, mobile data never', () {
    final networks = localNetworksOf([
      ('vEthernet (WSL)', InternetAddress('172.20.0.1')),
      ('rmnet_data0', InternetAddress('10.44.1.9')),
      ('eth1', InternetAddress('8.8.8.8')),
      ('Wi-Fi', InternetAddress('192.168.1.20')),
      ('Ethernet', InternetAddress('192.168.1.21')),
      ('eth2', InternetAddress('172.32.0.4')),
    ]);
    expect(networks.map((n) => n.label), ['192.168.1.0/24', '172.20.0.0/24']);
    expect(networks.first.others, hasLength(253));
    expect(networks.first.others, isNot(contains('192.168.1.20')));
  });

  test('servers are found by their banner, also when it comes after other lines, and the rest are not', () async {
    final ssh = await listen('127.0.0.5', 'Welcome\r\nSSH-2.0-OpenSSH_9.9\r\n');
    await listen('127.0.0.9', 'HTTP/1.1 400 Bad Request\r\n\r\n', port: ssh.port);
    final silent = await ServerSocket.bind('127.0.0.12', ssh.port);
    addTearDown(silent.close);
    final search = NetworkSearch(loopback, sshPort: ssh.port, namesAddress: loopback.address, namesPort: 9);
    var told = 0;
    search.addListener(() => told++);
    await search.run();
    expect(search.servers.map((s) => (s.address, s.banner)), [('127.0.0.5', 'SSH-2.0-OpenSSH_9.9')]);
    expect((search.done, search.total, search.running), (253, 253, false));
    expect(told, greaterThan(253));
  });

  test('announced servers get their names, and are found on the port they announce', () async {
    final usual = await listen('127.0.0.5', 'SSH-2.0-usual\r\n');
    final other = await listen('127.0.0.6', 'SSH-2.0-other\r\n');
    final responder = await RawDatagramSocket.bind('127.0.0.1', 0);
    addTearDown(responder.close);
    responder.listen((event) {
      final question = event == RawSocketEvent.read ? responder.receive() : null;
      if (question == null) return;
      final asked = String.fromCharCodes(question.data);
      final records = [
        if (asked.contains('_ssh') && asked.contains('nas'))
          ('nas._ssh._tcp.local', DnsType.srv, service(other.port, 'nas.local'))
        else if (asked.contains('_ssh'))
          ('_ssh._tcp.local', DnsType.ptr, pointer('nas._ssh._tcp.local'))
        else if (asked.contains('nas'))
          ('nas.local', DnsType.a, [127, 0, 0, 6]),
        if (asked.contains('in-addr')) ('5.0.0.127.in-addr.arpa', DnsType.ptr, pointer('printer.local')),
      ];
      responder.send(answer(records), question.address, question.port);
    });
    final search = NetworkSearch(
      loopback,
      sshPort: usual.port,
      namesAddress: loopback.address,
      namesPort: responder.port,
    );
    await search.run();
    expect(search.servers.map((s) => (search.nameOf(s), s.port)), [('printer', usual.port), ('nas', other.port)]);
  });

  test('a device that announces many ports gets only a few connections', () async {
    var connections = 0;
    final servers = <ServerSocket>[];
    for (var i = 0; i < 40; i++) {
      final server = await ServerSocket.bind('127.0.0.6', 0);
      server.listen((client) {
        connections++;
        client.destroy();
      });
      addTearDown(server.close);
      servers.add(server);
    }
    final responder = await RawDatagramSocket.bind('127.0.0.1', 0);
    addTearDown(responder.close);
    responder.listen((event) {
      final question = event == RawSocketEvent.read ? responder.receive() : null;
      if (question == null || !String.fromCharCodes(question.data).contains('_workstation')) return;
      responder.send(
        answer([
          for (final (i, server) in servers.indexed)
            ('s$i._ssh._tcp.local', DnsType.srv, service(server.port, 'nas.local')),
          ('nas.local', DnsType.a, [127, 0, 0, 6]),
        ]),
        question.address,
        question.port,
      );
    });
    await NetworkSearch(loopback, sshPort: 9, namesAddress: loopback.address, namesPort: responder.port).run();
    expect(connections, inInclusiveRange(1, 4));
  });

  test('a name from the network cannot change how the text around it reads', () async {
    final ssh = await listen('127.0.0.5', 'SSH-2.0-x\r\n');
    final responder = await RawDatagramSocket.bind('127.0.0.1', 0);
    addTearDown(responder.close);
    responder.listen((event) {
      final question = event == RawSocketEvent.read ? responder.receive() : null;
      if (question == null || !String.fromCharCodes(question.data).contains('in-addr')) return;
      responder.send(
        answer([
          (
            '5.0.0.127.in-addr.arpa',
            DnsType.ptr,
            [
              10,
              ...'web-'.codeUnits,
              ...[0xe2, 0x80, 0xae, 0x0a],
              ...'xy'.codeUnits,
              5,
              ...'local'.codeUnits,
              0,
            ],
          ),
        ]),
        question.address,
        question.port,
      );
    });
    final search = NetworkSearch(
      loopback,
      sshPort: ssh.port,
      namesAddress: loopback.address,
      namesPort: responder.port,
    );
    await search.run();
    expect(search.nameOf(search.servers.single), 'web- xy');
  });

  test('stopping ends the search at once and nothing is added after it', () async {
    final slow = await listen('127.0.0.5', 'SSH-2.0-slow\r\n', wait: const Duration(milliseconds: 300));
    final search = NetworkSearch(loopback, sshPort: slow.port, namesAddress: loopback.address, namesPort: 9);
    final running = search.run();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    search.stop();
    expect(search.running, isFalse);
    await running.timeout(const Duration(seconds: 4));
    expect(search.servers, isEmpty);
  });
}

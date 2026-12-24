import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../vault/outside_text.dart';
import 'dns_message.dart';

class LocalNetwork {
  const LocalNetwork({required this.interface, required this.address});

  final String interface;
  final InternetAddress address;

  String get _start => address.address.substring(0, address.address.lastIndexOf('.'));

  String get label => '$_start.0/24';

  bool contains(String other) => other.startsWith('$_start.');

  List<String> get others => [
    for (var last = 1; last < 255; last++)
      if ('$_start.$last' != address.address) '$_start.$last',
  ];
}

bool _isPrivate(InternetAddress address) => switch (address.rawAddress) {
  [10, ...] || [192, 168, ...] => true,
  [172, final second, ...] => second >= 16 && second < 32,
  _ => false,
};

final _virtualInterface = RegExp(
  r'vEthernet|WSL|docker|veth|br-|virbr|VirtualBox|VMware|Hyper-V|tun|tap|wg|ppp|ipsec|wt0|tailscale|zerotier|utun|clat',
  caseSensitive: false,
);
final _mobileData = RegExp(r'^(rmnet|ccmni|pdp|wwan|seth|v4-)', caseSensitive: false);

Future<List<LocalNetwork>> findLocalNetworks() async => localNetworksOf([
  for (final interface in await NetworkInterface.list(type: InternetAddressType.IPv4))
    for (final address in interface.addresses) (interface.name, address),
]);

List<LocalNetwork> localNetworksOf(List<(String, InternetAddress)> interfaces) {
  final networks = <String, LocalNetwork>{};
  final physicalFirst = [
    ...interfaces.where((i) => !_virtualInterface.hasMatch(i.$1)),
    ...interfaces.where((i) => _virtualInterface.hasMatch(i.$1)),
  ];
  for (final (interface, address) in physicalFirst) {
    if (!_isPrivate(address) || _mobileData.hasMatch(interface)) continue;
    final network = LocalNetwork(interface: interface, address: address);
    networks.putIfAbsent(network.label, () => network);
  }
  return networks.values.toList();
}

class FoundServer {
  const FoundServer({required this.address, required this.port, required this.banner});

  final String address;
  final int port;
  final String banner;

  String get id => '$address:$port';
}

class NetworkSearch extends ChangeNotifier {
  NetworkSearch(this.network, {this.sshPort = 22, InternetAddress? namesAddress, this.namesPort = 5353})
    : _namesAddress = namesAddress ?? InternetAddress('224.0.0.251');

  final LocalNetwork network;
  final int sshPort;
  final InternetAddress _namesAddress;
  final int namesPort;

  static const _together = 48;
  static const _mostAnnouncedPorts = 3;
  static const _connectTime = Duration(milliseconds: 900);
  static const _bannerTime = Duration(milliseconds: 1500);
  static const _namesTime = Duration(seconds: 3);
  static const _lastNamesTime = Duration(milliseconds: 700);
  static const _services = ['_ssh._tcp.local', '_sftp-ssh._tcp.local', '_workstation._tcp.local'];
  static const _sshServices = ['_ssh._tcp.local', '_sftp-ssh._tcp.local'];

  final _servers = <String, FoundServer>{};
  final _names = <String, String>{};
  final _asked = <DnsQuestion>{};
  final _ports = <(String target, int port)>{};
  final _addresses = <String, String>{};
  final _checked = <String>{};
  final _waiting = Queue<(String address, int port)>();
  final _announcedPorts = <String, int>{};
  var _workers = 0;
  Completer<void>? _allChecked;
  RawDatagramSocket? _socket;
  bool _stopped = false;
  bool running = false;
  int done = 0;

  int get total => network.others.length;

  List<FoundServer> get servers => _servers.values.toList()..sort((a, b) => _order(a).compareTo(_order(b)));

  static int _order(FoundServer server) =>
      InternetAddress(server.address).rawAddress.fold(0, (all, byte) => all << 8 | byte) << 16 | server.port;

  String nameOf(FoundServer server) => _names[server.address] ?? '';

  void stop() {
    if (_stopped) return;
    _stopped = true;
    _waiting.clear();
    _socket?.close();
    running = false;
    notifyListeners();
  }

  Future<void> run() async {
    running = true;
    notifyListeners();
    final names = _listenForNames();
    _checkSoon([for (final address in network.others) (address, sshPort)]);
    await names;
    await _allChecked?.future;
    if (!_stopped && servers.any((server) => nameOf(server).isEmpty)) await Future<void>.delayed(_lastNamesTime);
    stop();
  }

  void _checkSoon(Iterable<(String, int)> servers) {
    if (_stopped) return;
    _waiting.addAll(servers.where((server) => _checked.add('${server.$1}:${server.$2}')));
    while (_workers < _together && _waiting.isNotEmpty) {
      _workers++;
      _allChecked ??= Completer();
      _work();
    }
  }

  Future<void> _work() async {
    while (_waiting.isNotEmpty) {
      final (address, port) = _waiting.removeFirst();
      await _check(address, port);
      if (_stopped) break;
      if (port == sshPort) done++;
      notifyListeners();
    }
    if (--_workers > 0) return;
    _allChecked?.complete();
    _allChecked = null;
  }

  Future<void> _check(String address, int port) async {
    final Socket socket;
    try {
      socket = await Socket.connect(address, port, timeout: _connectTime);
    } on SocketException {
      return;
    }
    try {
      final banner = await _bannerOf(socket).timeout(_bannerTime);
      if (banner == null || _stopped) return;
      final server = FoundServer(address: address, port: port, banner: banner);
      _servers[server.id] = server;
      _ask([('${address.split('.').reversed.join('.')}.in-addr.arpa', DnsType.ptr)]);
      notifyListeners();
    } on TimeoutException {
      return;
    } on SocketException {
      return;
    } finally {
      socket.destroy();
    }
  }

  static Future<String?> _bannerOf(Stream<List<int>> bytes) async {
    const mostBytes = 4096;
    final text = StringBuffer();
    await for (final chunk in bytes) {
      text.write(String.fromCharCodes(chunk));
      final banner = RegExp(r'^SSH-[ -~]*(?=\r?\n)', multiLine: true).firstMatch('$text');
      if (banner != null) return banner[0];
      if (text.length > mostBytes) return null;
    }
    return null;
  }

  Future<void> _listenForNames() async {
    final RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(network.address, 0);
    } on SocketException {
      return;
    }
    if (_stopped) return socket.close();
    _socket = socket;
    try {
      socket.setRawOption(
        RawSocketOption(RawSocketOption.levelIPv4, RawSocketOption.IPv4MulticastInterface, network.address.rawAddress),
      );
    } on SocketException {
      _socket = null;
      return socket.close();
    }
    socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final message = socket.receive();
      if (message != null) _learn(dnsRecords(message.data));
    }, onError: (Object _) {});
    _ask([for (final service in _services) (service, DnsType.ptr)]);
    await Future<void>.delayed(_namesTime);
  }

  void _ask(List<DnsQuestion> questions) {
    final socket = _socket;
    if (socket == null) return;
    final unasked = questions.where(_asked.add).toList();
    if (unasked.isEmpty) return;
    try {
      socket.send(dnsQuery(Random().nextInt(0x10000), unasked), _namesAddress, namesPort);
    } on SocketException {
      return;
    }
  }

  void _learn(List<DnsRecord> records) {
    for (final record in records) {
      switch (record.type) {
        case DnsType.ptr when _services.contains(record.name):
          _ask([(record.target, DnsType.srv)]);
        case DnsType.ptr when record.name.endsWith('.in-addr.arpa'):
          final address = record.name.replaceFirst('.in-addr.arpa', '').split('.').reversed.join('.');
          if (network.contains(address)) _names.putIfAbsent(address, () => _shortName(record.target));
        case DnsType.srv:
          if (_sshServices.any((service) => record.name.endsWith('.$service'))) {
            _ports.add((record.target, record.port));
          }
          _ask([(record.target, DnsType.a)]);
        case DnsType.a when network.contains(record.target):
          _addresses[record.name] = record.target;
          _names[record.target] = _shortName(record.name);
        default:
          break;
      }
    }
    notifyListeners();
    _checkSoon([
      for (final (target, port) in _ports)
        if (_addresses[target] case final address? when port != sshPort && _isFirstFew(address, port)) (address, port),
    ]);
  }

  bool _isFirstFew(String address, int port) {
    if (_checked.contains('$address:$port')) return false;
    final before = _announcedPorts[address] ?? 0;
    if (before == _mostAnnouncedPorts) return false;
    _announcedPorts[address] = before + 1;
    return true;
  }

  static String _shortName(String name) => withoutControls(name.replaceFirst(RegExp(r'\.local\.?$'), ''));

  @override
  void notifyListeners() {
    if (hasListeners) super.notifyListeners();
  }
}

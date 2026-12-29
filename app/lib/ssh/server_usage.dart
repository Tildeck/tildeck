import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../vault/outside_text.dart';
import 'containers.dart' show containerFormat;

const usageReady = 'tildeck-ready';

const _usageScript = r'''
[ -r /proc/stat ] && [ -r /proc/meminfo ] || exit;
PATH=$PATH:/usr/sbin:/sbin:/usr/local/bin:/snap/bin;
docker=$(command -v docker);
ask_docker() { if [ "$pid" = sudo ]; then sudo -n "$docker" "$@"; else "$docker" "$@"; fi </dev/null 2>&1; };
say() { if out=$(ask_docker "$@"); then echo ok; else echo failed; fi; printf "%s\n" "$out"; };
born() { sed "s/.*) //" "/proc/$1/stat" 2>/dev/null | tail -n 1 | cut -d " " -f 20; };
echo; echo "tildeck-ready $(getconf PAGESIZE 2>/dev/null || echo 4096)${docker:+ docker}";
while read -r mark ask pid start; do
case $ask in
totals) head -n 1 /proc/stat; grep -E "^(MemTotal|MemAvailable|MemFree|Buffers|Cached):" /proc/meminfo ;;
disk) (set -- /;
while read -r device at type more; do
case "$device $type" in
*" squashfs" | *" iso9660") ;;
/dev/* | *" zfs") at=$(printf %b "$at"); if [ -d "$at" ]; then set -- "$@" "$at"; fi ;;
esac;
done </proc/mounts;
df -kP "$@" 2>/dev/null) ;;
processes) head -n 1 /proc/stat;
LC_ALL=C grep -sH "" /proc/[0-9]*/stat | LC_ALL=C awk -v me=$$ "
function put() {
n = split(text, part, /[)] /); split(part[n], f, \" \");
if (pid == \"\" || pid == me || f[2] == me || f[1] == \"Z\" || int(f[7] / 2097152) % 2) return;
at = index(text, \"(\");
print pid, f[12] + f[13], f[20], f[22], substr(text, at + 1, length(text) - length(part[n]) - at - 2) }
{ split(\$0, path, \"/\"); more = substr(\$0, index(\$0, \":\") + 1) \" \";
if (path[3] == pid) text = text more; else { put(); pid = path[3]; text = more } }
END { put() }" ;;
commands) { ps -ww -eo pid,user:32,args 2>/dev/null || ps -o pid,user,args; } 2>/dev/null | cut -c 1-240 ;;
ports) ss -tlnp 2>/dev/null || grep -h " 0A " /proc/net/tcp /proc/net/tcp6 2>/dev/null ;;
end) if [ "$(born "$pid")" = "$start" ]; then kill "$pid" 2>/dev/null && echo sent || echo refused; else echo gone; fi ;;
containers) say ps -a --no-trunc --format "CONTAINER_FORMAT" ;;
loads) say stats --no-stream --no-trunc --format "{{.ID}}|{{.CPUPerc}}|{{.MemUsage}}";
[ "$cpus" -gt 0 ] 2>/dev/null || cpus=$(ask_docker info --format "{{.NCPU}}");
echo "cpus $cpus" ;;
esac;
echo "$mark";
done''';

final usageCommand =
    "exec sh -c '${_usageScript.replaceAll('\n', ' ').replaceFirst('CONTAINER_FORMAT', containerFormat.replaceAll('"', r'\"'))}' sh";

typedef CpuTimes = ({int busy, int total});
typedef MemoryUse = ({int used, int total});
typedef DiskUse = ({String mount, int used, int free});
typedef ProcessReading = ({int pid, int ticks, int start, int memory, String name});
typedef ProcessOwner = ({String user, String command});

final _spaces = RegExp(r'\s+');

List<String> _fields(String line) => line.trim().split(_spaces);

CpuTimes? parseCpu(List<String> lines) {
  for (final line in lines) {
    final fields = _fields(line);
    if (fields.first != 'cpu' || fields.length < 5) continue;
    final times = [for (final field in fields.skip(1).take(8)) int.tryParse(field) ?? 0];
    final total = times.fold(0, (sum, time) => sum + time);
    final idle = times[3] + (times.length > 4 ? times[4] : 0);
    return (busy: total - idle, total: total);
  }
  return null;
}

double? cpuShare(CpuTimes? before, CpuTimes? now) {
  if (before == null || now == null || now.total <= before.total) return null;
  return ((now.busy - before.busy) / (now.total - before.total)).clamp(0.0, 1.0);
}

MemoryUse? parseMemory(List<String> lines) {
  final kilobytes = <String, int>{};
  for (final line in lines) {
    final fields = _fields(line);
    final size = fields.length < 2 ? null : int.tryParse(fields[1]);
    if (size != null && fields.first.endsWith(':')) kilobytes[fields.first] = size;
  }
  final total = kilobytes['MemTotal:'];
  if (total == null || total <= 0) return null;
  final available =
      kilobytes['MemAvailable:'] ??
      ['MemFree:', 'Buffers:', 'Cached:'].fold<int>(0, (sum, name) => sum + (kilobytes[name] ?? 0));
  return (used: (total - available).clamp(0, total) * 1024, total: total * 1024);
}

final _disk = RegExp(r'^(\S.*?)\s+\d+\s+(\d+)\s+(-?\d+)\s+\S+\s+(/.*)$');
final _systemMount = RegExp(r'^/(boot|efi|etc)(/|$)');

List<DiskUse> parseDisks(List<String> lines) {
  final volumes = <String>{};
  final disks = <String, DiskUse>{};
  for (final line in lines) {
    final found = _disk.firstMatch(line);
    if (found == null) continue;
    final [device!, usedKilobytes!, freeKilobytes!, mount!] = found.groups(const [1, 2, 3, 4]);
    if (_systemMount.hasMatch(mount) || !volumes.add(device)) continue;
    final used = int.parse(usedKilobytes) * 1024, free = math.max(0, int.parse(freeKilobytes)) * 1024;
    if (used + free == 0) continue;
    final zfsPoolOrDevice = device.startsWith('/') ? device : device.split('/').first;
    disks.update(
      zfsPoolOrDevice,
      (disk) => (mount: disk.mount, used: disk.used + used, free: disk.free),
      ifAbsent: () => (mount: withoutControls(mount), used: used, free: free),
    );
  }
  return [...disks.values];
}

final _process = RegExp(r'^(\d+) (\d+) (\d+) (\d+) (.*)$');

List<ProcessReading> parseProcesses(List<String> lines, {required int pageSize}) => [
  for (final line in lines)
    if (_process.firstMatch(line) case final found?)
      (
        pid: int.parse(found[1]!),
        ticks: int.parse(found[2]!),
        start: int.parse(found[3]!),
        memory: int.parse(found[4]!) * pageSize,
        name: withoutControls(found[5]!),
      ),
];

final _owner = RegExp(r'^\s*(\d+)\s+(\S+)\s+(.+)$');

Map<int, ProcessOwner> parseOwners(List<String> lines) => {
  for (final line in lines)
    if (_owner.firstMatch(line) case final found?)
      int.parse(found[1]!): (user: withoutControls(found[2]!), command: withoutControls(found[3]!)),
};

enum PortReach { everywhere, server, address }

class ListeningPort {
  const ListeningPort(this.port, {required this.reach, required this.address, this.program});

  final int port;
  final PortReach reach;
  final String address;
  final String? program;

  bool get _isIpv6 => address.contains(':');

  String get destination => switch (reach) {
    PortReach.address => address,
    _ => _isIpv6 ? '::1' : '127.0.0.1',
  };

  @override
  bool operator ==(Object other) => other is ListeningPort && other.port == port && other.destination == destination;

  @override
  int get hashCode => Object.hash(port, destination);

  bool _isAlsoOn(ListeningPort other) =>
      _isIpv6 &&
      !other._isIpv6 &&
      reach != PortReach.address &&
      (other.port, other.reach, other.program) == (port, reach, program);
}

final _program = RegExp(r'users:\(\("(.*?)",pid=');

List<ListeningPort> parsePorts(List<String> lines) {
  final found = <ListeningPort>{};
  for (final line in lines) {
    final fields = _fields(line);
    if (fields.length < 4) continue;
    final listening = fields.first == 'LISTEN'
        ? _fromSs(fields[3], _program.firstMatch(line)?[1])
        : fields[3] == '0A'
        ? _fromKernel(fields[1])
        : null;
    if (listening != null) found.add(listening);
  }
  return [
    for (final port in found)
      if (!found.any(port._isAlsoOn)) port,
  ]..sort((a, b) => a.port.compareTo(b.port));
}

ListeningPort? _fromSs(String local, String? program) {
  final colon = local.lastIndexOf(':');
  final port = int.tryParse(local.substring(colon + 1));
  if (colon < 1 || port == null) return null;
  final host = local.substring(0, colon).replaceAll(RegExp(r'[\[\]]|%.*'), '');
  final name = program == null ? null : withoutControls(program);
  return host == '*'
      ? ListeningPort(port, reach: PortReach.everywhere, address: '0.0.0.0', program: name)
      : _listening(InternetAddress.tryParse(host), port, name);
}

ListeningPort? _fromKernel(String local) {
  final parts = local.split(':');
  final port = parts.length == 2 ? int.tryParse(parts[1], radix: 16) : null;
  if (port == null || !const {8, 32}.contains(parts[0].length)) return null;
  final bytes = Uint8List(parts[0].length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    final byte = int.tryParse(parts[0].substring(i * 2, i * 2 + 2), radix: 16);
    if (byte == null) return null;
    bytes[i ~/ 4 * 4 + 3 - i % 4] = byte;
  }
  return _listening(InternetAddress.fromRawAddress(bytes), port, null);
}

const _ipv4InIpv6 = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff];

ListeningPort? _listening(InternetAddress? address, int port, String? program) {
  if (address == null || port <= 0 || port > 0xffff) return null;
  final bytes = address.rawAddress;
  final isMapped = bytes.length == 16 && List.generate(12, (i) => bytes[i] == _ipv4InIpv6[i]).every((same) => same);
  final plain = isMapped ? InternetAddress.fromRawAddress(bytes.sublist(12)) : address;
  final reach = plain.rawAddress.every((byte) => byte == 0)
      ? PortReach.everywhere
      : plain.address == '127.0.0.1' || plain.address == '::1'
      ? PortReach.server
      : PortReach.address;
  return ListeningPort(port, reach: reach, address: plain.address, program: program);
}

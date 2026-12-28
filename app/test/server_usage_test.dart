import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/host_os.dart';
import 'package:tildeck/ssh/server_usage.dart';

void main() {
  test('the CPU share counts the time between two readings', () {
    final before = parseCpu(['cpu  100 0 100 700 100 0 0 0 50 0']);
    final now = parseCpu(['cpu  130 0 110 740 120 0 0 0 80 0']);
    expect(cpuShare(before, now), closeTo(0.4, 0.001), reason: 'waiting for a disk is idle, guests are in user');
    expect(cpuShare(null, now), isNull);
    expect(cpuShare(now, before), isNull, reason: 'the server started again');
    expect(parseCpu(['MemTotal: 5 kB']), isNull);
  });

  test('memory that caches use counts as available, on old kernels too', () {
    expect(parseMemory(['MemTotal:  1000 kB', 'MemFree:  100 kB', 'MemAvailable:  700 kB', 'Cached: 650 kB']), (
      used: 300 * 1024,
      total: 1000 * 1024,
    ));
    expect(parseMemory(['MemTotal: 1000 kB', 'MemFree: 100 kB', 'Buffers: 50 kB', 'Cached: 250 kB'])!.used, 600 * 1024);
    expect(parseMemory(const []), isNull);
  });

  test('every disk is listed once, and boot partitions and files of a container are not', () {
    const header = 'Filesystem     1024-blocks      Used Available Capacity Mounted on';
    expect(
      parseDisks([
        header,
        '/dev/disk/by label/root  1000 600 300 67% /',
        '/dev/sda2 500 100 400 20% /boot',
        '/dev/sda1 500 100 400 20% /boot/efi',
        '/dev/sdd 500 100 400 20% /etc/hostname',
        '/dev/sdb1 1000 1000 -50 100% /mnt/my disk',
        '/dev/disk/by label/root  1000 600 300 67% /var/lib/docker/btrfs',
        '/dev/sdc1 0 0 0 - /empty',
      ]),
      [(mount: '/', used: 600 * 1024, free: 300 * 1024), (mount: '/mnt/my disk', used: 1000 * 1024, free: 0)],
    );
    expect(parseDisks([header]), isEmpty);
  });

  test('a ZFS pool is one disk that holds all of its datasets', () {
    expect(
      parseDisks([
        'rpool/ROOT/debian 700 200 500 29% /',
        'rpool/home 900 400 500 45% /home',
        'rpool/home 900 400 500 45% /srv/home',
        'tank 1000 0 1000 0% /tank',
        'tank/media 4000 3000 1000 75% /tank/media',
      ]),
      [(mount: '/', used: 600 * 1024, free: 500 * 1024), (mount: '/tank', used: 3000 * 1024, free: 1000 * 1024)],
    );
  });

  test('a process keeps its name, whatever is in it', () {
    final found = parseProcesses([
      'cpu  1 2 3 4',
      '23 7 1017959 2 x) S 1 ',
      '24 0 1017960 3 (((',
      'lines without numbers',
      '25 0 1017961 1 a\x1b[31mb',
    ], pageSize: 4096);
    expect(found.map((process) => (process.pid, process.ticks, process.start, process.memory, process.name)), [
      (23, 7, 1017959, 8192, 'x) S 1'),
      (24, 0, 1017960, 12288, '((('),
      (25, 0, 1017961, 4096, 'a[31mb'),
    ]);
  });

  test('owners are read from both kinds of ps', () {
    final found = parseOwners([
      '  PID USER     COMMAND',
      '    1 root     sleep 300',
      '   86 ops  python3 -m http.server',
    ]);
    expect(found, {1: (user: 'root', command: 'sleep 300'), 86: (user: 'ops', command: 'python3 -m http.server')});
  });

  test('ports from ss, one line for both address families', () {
    final found = parsePorts([
      'State  Recv-Q Send-Q Local Address:Port Peer Address:Port Process',
      'LISTEN 0 128 0.0.0.0:443 0.0.0.0:* users:(("nginx",pid=9,fd=6),("nginx",pid=8,fd=6))',
      'LISTEN 0 128 [::]:443 [::]:* users:(("nginx",pid=9,fd=7))',
      'LISTEN 0 128 *:9100 *:*',
      'LISTEN 0 128 127.0.0.1:5432 0.0.0.0:*',
      'LISTEN 0 128 [::1]:5432 [::]:*',
      'LISTEN 0 128 127.0.0.53%lo:53 0.0.0.0:*',
      'LISTEN 0 128 [::ffff:10.0.0.4]:8080 *:*',
    ]);
    expect(found.map((port) => (port.port, port.reach, port.address, port.destination, port.program)), [
      (53, PortReach.address, '127.0.0.53', '127.0.0.53', null),
      (443, PortReach.everywhere, '0.0.0.0', '127.0.0.1', 'nginx'),
      (5432, PortReach.server, '127.0.0.1', '127.0.0.1', null),
      (8080, PortReach.address, '10.0.0.4', '10.0.0.4', null),
      (9100, PortReach.everywhere, '0.0.0.0', '127.0.0.1', null),
    ]);
  });

  test('two services on one port, one for each address family, stay apart', () {
    final found = parsePorts([
      'LISTEN 0 128 127.0.0.1:8080 0.0.0.0:* users:(("shop",pid=9,fd=6))',
      'LISTEN 0 128 [::]:8080 [::]:* users:(("admin",pid=8,fd=7))',
      'LISTEN 0 128 127.0.0.1:9000 0.0.0.0:* users:(("shop",pid=9,fd=6))',
      'LISTEN 0 128 [::1]:9000 [::]:*',
    ]);
    expect(found.map((port) => (port.port, port.program, port.destination)), [
      (8080, 'shop', '127.0.0.1'),
      (8080, 'admin', '::1'),
      (9000, 'shop', '127.0.0.1'),
      (9000, null, '::1'),
    ]);
  });

  test('ports from the kernel, for servers without ss', () {
    const rest = '00000000:00000000 00:00000000 00000000 0 0 1 1 0 1';
    final found = parsePorts([
      '   0: 0100007F:1538 00000000:0000 0A $rest',
      '   1: 0400000A:1F90 00000000:0000 0A $rest',
      '   2: 0400000A:0016 0500000A:C000 01 $rest',
      '   0: 00000000000000000000000000000000:0050 00000000000000000000000000000000:0000 0A $rest',
      '   1: 00000000000000000000000001000000:1538 00000000000000000000000000000000:0000 0A $rest',
    ]);
    expect(found.map((port) => (port.port, port.reach, port.address)), [
      (80, PortReach.everywhere, '::'),
      (5432, PortReach.server, '127.0.0.1'),
      (8080, PortReach.address, '10.0.0.4'),
    ]);
  });

  test('the command stays one quoted word in every login shell', () {
    final script = usageCommand.substring("exec sh -c '".length, usageCommand.length - "' sh".length);
    expect(script, isNot(anyOf(contains("'"), contains('!'), contains('\n'))));
    expect(script, isNot(contains(r'\\')));
  });

  test('only Linux systems are read', () {
    expect(HostOs.values.where((os) => !os.isLinux), [HostOs.freebsd, HostOs.openbsd, HostOs.macos, HostOs.windows]);
  });
}

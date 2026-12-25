import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/ssh/mobaxterm_sessions.dart';
import 'package:tildeck/vault/host_csv.dart';
import 'package:tildeck/vault/import_file.dart';
import 'package:tildeck/vault/imported_host.dart';

import 'test_secrets.dart';

final sessions = [
  r'[Bookmarks]',
  r'SubRep=',
  r'ImgNum=42',
  r'Router=#98#1%10.0.0.1%23%admin%%2%%%%%0%0%%1080%#MobaFont%10%0%0%-1%15%236,236,236%30,30,30%180,180,192%0%-1%0%%xterm%-1%-1%_Std_Colors_0_%80%24%0%1%-1%<none>%%0%1%-1#0# #-1',
  r'',
  r'[Bookmarks_1]',
  r'SubRep=Production\Web',
  r'ImgNum=41',
  r'web01=#109#0%web01.example.com%22%deploy%%-1%-1%%%22%%0%0%0%_ProfileDir_\.ssh\id_ed25519%%-1%0%0%0%%1080%%0%0%1#MobaFont%10%0%0%-1%15%236,236,236%30,30,30%180,180,192%0%-1%0%%xterm%-1%-1%_Std_Colors_0_%80%24%0%1%-1%<none>%%0%1%-1#0# #-1',
  r'web02=#109#0%web02.example.com%2222%%%-1%-1%%gate1.example.com__PIPE__gate2.example.com%22__PIPE__2200%jump__PIPE__%0%0%0%%%-1%0%0%0%%1080%%0%0%1#MobaFont%10#0# #-1',
  r'Desktop=#91#4%10.0.0.9%3389%%-1%0%0%0%-1%0%0%-1#MobaFont%10#0# #-1',
  r'',
  r'[Bookmarks_2]',
  r'SubRep=Lab',
  r'ImgNum=41',
  r'web01=#109#0%lab-web.local%22%root%%-1%-1#MobaFont%10#0# #-1',
].join('\n');

Uint8List zipOf(String name, String text) => ZipEncoder().encodeBytes(Archive()..add(ArchiveFile.string(name, text)));

Uint8List lockedZipOf(String name, String text, String password) =>
    ZipEncoder(password: password).encodeBytes(Archive()..add(ArchiveFile.string(name, text)));

void main() {
  test("MobaXterm's sessions are recognized, and not taken for a CSV", () {
    expect(looksLikeMobaXterm(sessions), isTrue);
    expect(looksLikeMobaXterm('[Bookmarks]\nSubRep=\n'), isFalse, reason: 'no sessions');
    expect(looksLikeMobaXterm('Host web\n  HostName web.example.com\n'), isFalse);
    expect(looksLikeMobaXterm('name,host,port\nweb,web.example.com,22\n'), isFalse);
    expect(looksLikeHostsCsv(sessions), isFalse);
  });

  test('SSH and Telnet sessions come with their folders; other kinds are named as left out', () {
    final found = parseMobaXterm(sessions);
    final hosts = found.hosts;
    expect(
      [for (final h in hosts) (h.alias, h.address, h.port, h.user, h.group, h.telnet)],
      [
        ('Router', '10.0.0.1', 23, 'admin', '', true),
        ('web01', 'web01.example.com', 22, 'deploy', 'Production/Web', false),
        ('web02', 'web02.example.com', 2222, null, 'Production/Web', false),
        ('web01 (2)', 'lab-web.local', 22, 'root', 'Lab', false),
      ],
      reason: 'no RDP; the same name twice gets a number',
    );
    expect(found.unusable, [(name: 'Desktop', issue: ImportIssue.sessionKind)]);
    expect(hosts[1].identityFiles, [r'~\.ssh\id_ed25519'], reason: "MobaXterm's own name for the profile folder");
    expect(hosts[2].jumps, ['jump@gate1.example.com', 'gate2.example.com:2200']);
    expect([...hosts[0].identityFiles, ...hosts[1].jumps, ...hosts[3].jumps], isEmpty);
  });

  test('a MobaXterm backup is read from its zip or as plain text; one with a password stays closed', () async {
    final backup = zipOf('MobaXterm.ini', sessions);
    expect((await readImportFile('my.mobaconf', backup)).hosts, hasLength(4));
    expect((await readImportFile('my.mobaconf', utf8.encode(sessions))).hosts, hasLength(4));
    final locked = Uint8List.fromList(backup)..[6] |= 1;
    final refused = await readImportFile('my.mobaconf', locked);
    expect((refused.unlock == null, refused.hosts.isEmpty), (false, true));
    final other = await readImportFile('photos.zip', zipOf('photo.jpg', 'x'));
    expect((other.unlock == null, other.hosts.isEmpty), (true, true));
  });

  test('a backup with a password opens with it, and with no other', () async {
    final password = testSecret();
    final locked = await readImportFile('my.mobaconf', lockedZipOf('MobaXterm.ini', sessions, password));
    expect(await locked.unlock!(testSecret()), isNull);
    expect((await locked.unlock!(password))!.hosts, hasLength(4));
  });

  test("the accounts whose password stays behind are named, but not MobaXterm's own", () {
    final found = parseMobaXterm(
      '$sessions\n[Passwords]\nmobauser@mobaserver=x\nssh22:deploy@web01.example.com=x\ndeploy@web01.example.com=x\n',
    );
    expect(found.unusable.skip(1), [(name: 'deploy@web01.example.com', issue: ImportIssue.passwordLeftOut)]);
  });
  test('a damaged backup, or one that unpacks to far too much, holds nothing to import', () async {
    final backup = zipOf('MobaXterm.ini', sessions);
    for (var length = 31; length < backup.length; length += 7) {
      expect((await readImportFile('my.mobaconf', backup.sublist(0, length))).hosts.length, anyOf(0, 4));
    }
    final huge = zipOf('MobaXterm.ini', '$sessions\n${' ' * (17 * 1024 * 1024)}');
    expect((await readImportFile('my.mobaconf', huge)).hosts, isEmpty);
  });
}

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sodium/sodium_sumo.dart';
import 'package:tildeck/sync/sync_server.dart';
import 'package:tildeck/teams/team_crypto.dart';
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/team_log.dart';
import 'package:tildeck/teams/team_member.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_sync_server.dart';
import 'fake_team_server.dart';
import 'test_secrets.dart';

final examples = jsonDecode(File('../server/tests/team_log_examples.json').readAsStringSync()) as Map<String, dynamic>;

List<Map<String, dynamic>> listed(String kind) => (examples[kind] as List).cast();

List<SignedTeamEvent> eventsOf(Map<String, dynamic> example) => [
  for (final event in (example['events'] as List).cast<Map<String, dynamic>>())
    SignedTeamEvent(base64.decode(event['event'] as String), base64.decode(event['signature'] as String)),
];

Map<String, Object?> stateOf(Team team) => {
  'id': team.id,
  'number': team.number,
  'name': base64.encode(utf8.encode(team.name)),
  'members': team.members.keys.toList()..sort(),
  'owners': team.owners.toList()..sort(),
  'vaults': {
    for (final MapEntry(key: id, value: vault) in team.vaults.entries)
      id: {
        'generation': vault.generation,
        'check': vault.check,
        'access': {for (final MapEntry(:key, :value) in vault.access.entries) key: value.name},
      },
  },
  'deleted': team.deleted,
};

Matcher broken(String rule) => throwsA(isA<BrokenTeamList>().having((e) => e.rule, 'rule', rule));

void main() {
  late TeamCrypto crypto;
  late SodiumSumo sodium;
  final people = {for (final person in listed('people')) person['name'] as String: person};
  final keys = <String, MemberKeys>{};
  String account(String name) => people[name]!['account'] as String;

  setUpAll(() async {
    sodium = (await VaultCrypto.load()).sodium;
    crypto = TeamCrypto(sodium);
    for (final MapEntry(key: name, value: person) in people.entries) {
      final label = Uint8List.fromList(utf8.encode(person['vault_key_label'] as String));
      final vaultKey = SecureKey.fromList(sodium, sodium.crypto.genericHash(message: label, outLen: 32));
      keys[name] = crypto.memberKeys(vaultKey);
      vaultKey.dispose();
    }
  });

  tearDownAll(() {
    for (final pair in keys.values) {
      pair.dispose();
    }
  });

  TeamLog newTeam({String name = 'Operations'}) =>
      TeamLog.create(crypto, name: name, account: account('dana'), keys: keys['dana']!);
  TeamLog byDana(TeamLog log, TeamChange change) =>
      log.withChange(change, account: account('dana'), keys: keys['dana']!);
  TeamLog byNoam(TeamLog log, TeamChange change) =>
      log.withChange(change, account: account('noam'), keys: keys['noam']!);

  group('member keys', () {
    test('are the same as on the server and give the same security number', () {
      for (final MapEntry(key: name, value: person) in people.entries) {
        final public = keys[name]!.public;
        expect(public, (signing: person['signing_key'], receiving: person['receiving_key']));
        expect(crypto.securityNumber(person['account'] as String, public), person['security_number']);
      }
    });

    test('of another account give another security number', () {
      final dana = keys['dana']!.public, noam = keys['noam']!.public;
      final numbers = {
        crypto.securityNumber(account('dana'), dana),
        crypto.securityNumber(account('noam'), dana),
        crypto.securityNumber(account('dana'), noam),
        crypto.securityNumber(account('dana'), (signing: dana.signing, receiving: noam.receiving)),
      };
      expect(numbers, hasLength(4));
      expect(numbers.first, matches(RegExp(r'^\d{5}( \d{5}){7}$')));
    });

    test('are the same each time the vault opens, and the server keeps the first ones', () async {
      final dir = Directory.systemTemp.createTempSync('tildeck_member_keys');
      addTearDown(() => dir.deleteSync(recursive: true));
      final password = testSecret();
      PersonalVault open(String name) =>
          PersonalVault(crypto: VaultCrypto.load(), resolveFile: () async => File('${dir.path}/$name'));
      final teams = FakeTeamServer(crypto), fake = FakeSyncServer()..teams = teams;
      teams.accounts[fake.accountId] = FakeAccount(fake.accountId, 'user@example.test');
      final server = SyncServer('https://sync.example.test', client: fake.client);

      final vault = open('one');
      await vault.load();
      await vault.create(password);
      final before = vault.memberKeys, public = before.public;
      expect(vault.memberKeys, same(before));
      vault.lock();
      expect(() => vault.memberKeys, throwsStateError);
      expect(() => crypto.signEvent(before, Uint8List(1)), throwsStateError);
      expect(await vault.unlock(password), isTrue);
      expect(vault.memberKeys.public, public);
      final member = await TeamMember.publish(server, fake.tokenA, vault.memberKeys);
      expect(member.account, fake.accountId);
      await TeamMember.publish(server, fake.tokenB, vault.memberKeys);

      final other = open('two');
      await other.load();
      await other.create(password);
      await expectLater(
        TeamMember.publish(server, fake.tokenA, other.memberKeys),
        throwsA(isA<OtherMemberKeysOnServer>()),
      );
    });
  });

  group('examples shared with the server', () {
    for (final example in listed('accepted')) {
      test('accepted: ${example['name']}', () {
        final log = TeamLog.replay(crypto, eventsOf(example));
        expect(stateOf(log.team), example['team']);
      });
    }

    test('the app writes and signs every accepted event as the server example does', () {
      final nameOf = {for (final MapEntry(:key, :value) in people.entries) value['account']: key};
      for (final example in listed('accepted')) {
        for (final signed in eventsOf(example)) {
          final event = TeamEvent.decode(signed.bytes);
          expect(event.encode(), signed.bytes);
          expect(crypto.signEvent(keys[nameOf[event.account]]!, event.encode()), signed.signature);
        }
      }
    });

    for (final example in listed('refused')) {
      test('refused: ${example['name']}', () {
        final events = eventsOf(example);
        if (events.length > 1) TeamLog.replay(crypto, events.sublist(0, events.length - 1));
        expect(() => TeamLog.replay(crypto, events), throwsA(isA<BrokenTeamList>()));
      });
    }

    for (final example in listed('needs_update')) {
      test('asks for a newer app: ${example['name']}', () {
        expect(() => TeamLog.replay(crypto, eventsOf(example)), throwsA(isA<TeamNeedsNewerApp>()));
      });
    }
  });

  group('changes made on this device', () {
    test('two teams with the same name and owner have other ids', () {
      expect(newTeam().team.id, isNot(newTeam().team.id));
    });

    test('a change that breaks a rule is refused before it is sent, and the list stays as it was', () {
      final log = byDana(newTeam(), AddMember(account('noam'), keys['noam']!.public));
      expect(() => byDana(log, RemoveOwner(account('dana'))), broken('a team always has an owner'));
      expect(() => byNoam(log, const RenameTeam('Mine')), broken('only owners make this change'));
      expect(log.events, hasLength(2));
      expect(byDana(log, const RenameTeam('Ours')).team.name, 'Ours');
    });

    test('the state cannot be changed from outside', () {
      final state = SharedVaultState(
        generation: 1,
        check: crypto.randomText(),
        access: {account('dana'): TeamRole.manager},
      );
      final team = byDana(newTeam(), CreateVault(VaultCrypto.newId(), state)).team;
      expect(() => team.members.clear(), throwsUnsupportedError);
      expect(() => team.owners.clear(), throwsUnsupportedError);
      expect(() => team.vaults.clear(), throwsUnsupportedError);
      expect(() => team.vaults.values.single.access.clear(), throwsUnsupportedError);
    });

    test('a team has at most 100 members and 50 shared vaults', () {
      var log = newTeam();
      AddMember member(int number) =>
          AddMember('00000000-0000-4000-8000-${'$number'.padLeft(12, '0')}', keys['noam']!.public);
      CreateVault vault() => CreateVault(
        VaultCrypto.newId(),
        SharedVaultState(generation: 1, check: crypto.randomText(), access: {account('dana'): TeamRole.manager}),
      );
      for (var number = 0; number < 99; number++) {
        log = byDana(log, member(number));
      }
      for (var number = 0; number < 50; number++) {
        log = byDana(log, vault());
      }
      expect(() => byDana(log, member(99)), broken('the most members a team can have'));
      expect(() => byDana(log, vault()), broken('the most shared vaults a team can have'));
    });

    test('a name with half of a surrogate pair is refused', () {
      expect(() => newTeam(name: String.fromCharCode(0xd83d)), broken('not an event'));
    });
  });

  group('what the server shows', () {
    late TeamLog log;
    setUp(() => log = byDana(newTeam(), AddMember(account('noam'), keys['noam']!.public)));

    test('new events are taken', () {
      final longer = byDana(log, const RenameTeam('Ours'));
      expect(log.continuedBy(longer.events).team.name, 'Ours');
      expect(log.continuedBy(log.events).team.number, 2);
    });

    test('a list without its newest events is a server that went back', () {
      final removed = byDana(log, RemoveMember(account('noam')));
      expect(() => removed.continuedBy(log.events), throwsA(isA<ServerWentBack>()));
      expect(() => removed.continuedBy(const []), throwsA(isA<ServerWentBack>()));
    });

    test('another event in place of one the device has is a server that went back', () {
      final removed = byDana(log, RemoveMember(account('noam')));
      final instead = byDana(byDana(log, const RenameTeam('Ours')), const RenameTeam('Theirs'));
      expect(() => removed.continuedBy(instead.events), throwsA(isA<ServerWentBack>()));
    });

    test('an event from another list, left out, or in another place is refused', () {
      final longer = byDana(byDana(log, const RenameTeam('Ours')), const RenameTeam('Theirs')).events;
      final other = byDana(byDana(newTeam(), const RenameTeam('One')), const RenameTeam('Two')).events;
      for (final forged in [
        [...log.events, other.last],
        [...log.events, longer.last],
        [...log.events, longer[3], longer[2]],
        [...log.events, longer[2], longer[2]],
      ]) {
        expect(() => log.continuedBy(forged), broken('not the next event'));
      }
    });
  });
}

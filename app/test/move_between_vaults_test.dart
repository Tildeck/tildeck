import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:tildeck/database/database_kind.dart';
import 'package:tildeck/mosh/start.dart' show defaultMoshCommand;
import 'package:tildeck/ssh/known_hosts.dart' show KnownHost;
import 'package:tildeck/ssh/ssh_connector.dart' show TerminalCharset;
import 'package:tildeck/teams/team_event.dart';
import 'package:tildeck/teams/teams.dart';
import 'package:tildeck/vault/command_store.dart';
import 'package:tildeck/vault/copy_between_vaults.dart';
import 'package:tildeck/vault/folder_place.dart';
import 'package:tildeck/vault/host_settings.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/move_between_vaults.dart';
import 'package:tildeck/vault/own_sign_in.dart';
import 'package:tildeck/vault/vault.dart';

import 'teams_support.dart';
import 'test_secrets.dart';

HostEntry _host(
  String id, {
  String group = '',
  String username = 'ops',
  String? password,
  String? keyId,
  String? identityId,
  String? jumpHostId,
  String? proxyId,
  bool? agentForwarding,
}) => HostEntry(
  id: id,
  name: id,
  group: group,
  host: '$id.example.com',
  username: username,
  password: password,
  auth: keyId == null ? HostAuth.password : HostAuth.key,
  keyId: keyId,
  identityId: identityId,
  jumpHostId: jumpHostId,
  proxyId: proxyId,
  agentForwarding: agentForwarding,
);

KeyEntry _key(String id) => KeyEntry(id: id, name: id, privateKey: testSecret(), keyType: 'ssh-ed25519');

DatabaseEntry _database(String id, String hostId, {String? password}) => DatabaseEntry(
  id: id,
  hostId: hostId,
  kind: DatabaseKind.postgres,
  port: 5432,
  username: 'app',
  password: password,
  database: 'shop',
);

EntrySecret _password(VaultEntry entry) => (entryId: entry.id, kind: SecretKind.password);
EntrySecret _privateKey(KeyEntry key) => (entryId: key.id, kind: SecretKind.privateKey);

HostEntry _everyoneOnTheirOwn(HostEntry host) => host.copyWith(ownSignIn: () => true);

OwnSignInForSharedHostEntry _ownSignIn(
  TeamDevice person,
  String hostId, {
  SharedVault? vault,
  String id = 'own',
  String? identityId,
  String? keyId,
  String? password,
}) => OwnSignInForSharedHostEntry(
  id: '$id-$hostId',
  ownAccount: (vault ?? person.shared).account,
  vault: (vault ?? person.shared).vaultId,
  hostId: hostId,
  username: 'dana',
  identityId: identityId,
  keyId: keyId,
  password: password,
  serverKey: password == null ? null : _serverKey,
);

const _serverKey = KnownHost(type: 'ssh-ed25519', fingerprint: 'SHA256:server');

extension on Vault {
  HostEntry hostNamed(String name) => hosts.singleWhere((host) => host.name == name);
  Set<String> get groupNames => {for (final group in groups) group.name};
  List<OwnSignInForSharedHostEntry> get ownSignIns => [...everything.whereType<OwnSignInForSharedHostEntry>()];
}

void main() {
  late TeamWorld world;
  late TeamDevice dana;

  setUp(() async {
    world = await TeamWorld.create();
    dana = await world.person(danaId, 'dana');
    await dana.createTeam();
  });
  tearDown(() => world.close());

  Future<void> given({List<VaultEntry> personal = const [], List<VaultEntry> shared = const []}) async {
    await dana.vault.putAll(personal);
    await dana.shared.putAll(shared);
    await dana.sync();
  }

  MovePlan toShared(List<HostEntry> hosts, {Set<EntrySecret> unticked = const {}}) =>
      MovePlan.of(dana.vault, dana.shared, hosts, unticked: unticked);

  MovePlan folderToShared(String path, {bool merges = false, Set<EntrySecret> unticked = const {}}) => MovePlan.of(
    dana.vault,
    dana.shared,
    const [],
    folder: merges ? FolderPlace.into(path, dana.shared) : FolderPlace.asNew(path, dana.shared),
    unticked: unticked,
  );

  Future<void> moves(MovePlan plan) async => expect(await plan.carryOut(), MoveOutcome.moved);

  Future<(SharedVault, SharedVault)> twoSharedVaults() async {
    await dana.teams.createSharedVault(dana.team.id, 'Customers');
    SharedVault named(String name) => dana.vault.sharedVaults.singleWhere((one) => one.name == name);
    return (named('Production'), named('Customers'));
  }

  KnownHostEntry trusted(String host, String fingerprint) =>
      KnownHostEntry(id: 'trusted', host: host, port: 22, keyType: 'ssh-ed25519', fingerprint: fingerprint);

  group('where every user signs in with their own details', () {
    test('a host keeps that in another shared vault, and the details go along', () async {
      final password = testSecret();
      await given(shared: [_everyoneOnTheirOwn(_host('web')), _everyoneOnTheirOwn(_host('db'))]);
      final (from, to) = await twoSharedVaults();
      await dana.vault.putAll([
        for (final host in ['web', 'db']) _ownSignIn(dana, host, vault: from, password: password),
      ]);
      final plan = MovePlan.of(from, to, [from.hostNamed('web')]);
      expect([plan.hostsLosingOwnSignIn, plan.hostsSigningInByFolder], everyElement(isEmpty));
      await moves(plan);
      final web = to.hostNamed('web'), own = OwnSignIn.of(to, web);
      expect(signsInAsTheUser(to, web), isTrue);
      expect((own.username, own.password == password), ('dana', true));
      expect(own.choice!.serverKey!.fingerprint, _serverKey.fingerprint);
      expect({for (final own in dana.vault.ownSignIns) own.hostId}, {'db', web.id});
      expect(to.everything.any((entry) => entry.dataJson().toString().contains(password)), isFalse);
    });

    test('only the details in use go along, and those of another account stay as they are', () async {
      await given(
        shared: [
          _everyoneOnTheirOwn(_host('web')),
          _host('db', password: testSecret()),
        ],
        personal: [_key('key')],
      );
      final (from, to) = await twoSharedVaults();
      final inUse = _ownSignIn(dana, 'web', vault: from, id: 'a', password: testSecret());
      final ofAnother = OwnSignInForSharedHostEntry.fromJson('0', {
        ...inUse.dataJson(),
        'own_account': 'another account',
      });
      await dana.vault.putAll([
        inUse,
        ofAnother,
        _ownSignIn(dana, 'web', vault: from, id: 'b', password: testSecret()),
        _ownSignIn(dana, 'db', vault: from, password: testSecret()),
      ]);
      await dana.vault.rememberOwnKey(from, 'web', 'key');
      final plan = MovePlan.of(from, to, from.hosts);
      expect(plan.hostsLosingOwnSignIn.map((host) => host.name), ['db']);
      await moves(plan);
      expect(dana.vault.ownKeysForSharedHosts, isEmpty);
      final [foreign, own] = dana.vault.ownSignIns..sort((a, b) => a.id == '0' ? -1 : 1);
      expect(foreign.dataJson(), ofAnother.dataJson());
      expect((own.hostId, own.password == inUse.password), (to.hostNamed('web').id, true));
    });

    test('details that an own key replaced are named as deleted, although the key goes along', () async {
      await given(personal: [_key('key')], shared: [_host('web')]);
      await dana.vault.put(_ownSignIn(dana, 'web', password: testSecret()));
      await dana.vault.rememberOwnKey(dana.shared, 'web', 'key');
      final plan = MovePlan.of(dana.shared, dana.vault, dana.shared.hosts);
      expect(plan.hostsLosingOwnSignIn.map((host) => host.name), ['web']);
      await moves(plan);
      expect(dana.vault.hosts.single.keyId, 'key');
    });

    test('the key that the user chose for a shared host goes along to another shared vault', () async {
      await given(personal: [_key('key')], shared: [_host('web')]);
      final (from, to) = await twoSharedVaults();
      await dana.vault.rememberOwnKey(from, 'web', 'key');
      await moves(MovePlan.of(from, to, from.hosts));
      expect(dana.vault.ownKeyFor(to, to.hosts.single.id)!.id, 'key');
      expect(dana.vault.ownKeysForSharedHosts, hasLength(1));
      expect(to.keys, isEmpty);
    });

    test('a jump host that is copied brings its details, and keeps them where it stays', () async {
      final password = testSecret();
      await given(
        shared: [
          _everyoneOnTheirOwn(_host('gate')),
          _host('web', jumpHostId: 'gate'),
        ],
      );
      final (from, to) = await twoSharedVaults();
      await dana.vault.put(_ownSignIn(dana, 'gate', vault: from, password: password));
      await moves(MovePlan.of(from, to, [from.hostNamed('web')]));
      for (final vault in [from, to]) {
        expect(OwnSignIn.of(vault, vault.hostNamed('gate')).password == password, isTrue);
      }
    });

    test('nothing is deleted when the details did not reach the server', () async {
      await given(shared: [_everyoneOnTheirOwn(_host('web'))]);
      final (from, to) = await twoSharedVaults();
      await dana.vault.put(_ownSignIn(dana, 'web', vault: from, password: testSecret()));
      await dana.sync();
      final plan = MovePlan.of(from, to, from.hosts);
      dana.own.duringPush = () async => throw http.ClientException('the connection was lost');
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      expect(OwnSignIn.of(from, from.hosts.single).password, isNotNull);
    });

    test('in the personal vault they become the sign-in of the host', () async {
      final password = testSecret();
      const identity = IdentityEntry(id: 'who', name: 'who', username: 'dana.w', keyId: 'key');
      await given(
        personal: [_key('key'), identity, trusted('web.example.com', _serverKey.fingerprint)],
        shared: [
          GroupEntry(id: 'folder', name: 'servers', password: testSecret(), ownSignIn: true),
          for (final id in ['web', 'db', 'mail']) _host(id, group: 'servers'),
          const IdentityEntry(id: 'name', name: 'name', username: 'deploy'),
          _host('old', identityId: 'name'),
        ],
      );
      await dana.vault.putAll([
        _ownSignIn(dana, 'web', password: password),
        _ownSignIn(dana, 'db', identityId: 'who'),
        _ownSignIn(dana, 'mail', keyId: 'key'),
      ]);
      await dana.vault.rememberOwnKey(dana.shared, 'old', 'key');
      final plan = MovePlan.of(dana.shared, dana.vault, const [], folder: FolderPlace.asNew('servers', dana.vault));
      expect([plan.hostsLosingOwnSignIn, plan.hostsSigningInByFolder], everyElement(isEmpty));
      await moves(plan);
      await moves(MovePlan.of(dana.shared, dana.vault, dana.shared.hosts));
      SignIn signIn(String name) => SignIn.of(dana.vault, dana.vault.hostNamed(name));
      expect((signIn('web').username, signIn('web').password == password), ('dana', true));
      expect(
        (signIn('db').username, signIn('db').keyId, dana.vault.hostNamed('db').identityId),
        ('dana.w', 'key', 'who'),
      );
      expect((signIn('mail').username, signIn('mail').keyId, signIn('mail').password), ('dana', 'key', null));
      expect((signIn('old').username, signIn('old').keyId), ('deploy', 'key'));
      expect(dana.vault.keys, hasLength(1));
      expect([dana.vault.ownSignIns, dana.vault.ownKeysForSharedHosts], everyElement(isEmpty));
    });

    test('a password does not go to the personal vault when another server is trusted at that address', () async {
      final password = testSecret();
      await given(
        personal: [
          trusted('WEB.example.com', 'SHA256:another'),
          IdentityEntry(id: 'who', name: 'who', username: 'dana', password: password),
        ],
        shared: [_everyoneOnTheirOwn(_host('web'))],
      );
      for (final own in [_ownSignIn(dana, 'web', password: password), _ownSignIn(dana, 'web', identityId: 'who')]) {
        await dana.vault.put(own);
        final plan = MovePlan.of(dana.shared, dana.vault, dana.shared.hosts);
        expect(plan.hostsLosingOwnSignIn.map((host) => host.name), ['web']);
      }
      await moves(MovePlan.of(dana.shared, dana.vault, dana.shared.hosts));
      final web = dana.vault.hosts.single;
      expect((web.password, web.identityId), (null, null));
    });

    test('a move asks again when another server becomes trusted at that address meanwhile', () async {
      await given(shared: [_everyoneOnTheirOwn(_host('web'))]);
      await dana.vault.put(_ownSignIn(dana, 'web', password: testSecret()));
      final plan = MovePlan.of(dana.shared, dana.vault, dana.shared.hosts);
      await dana.vault.put(trusted('web.example.com', 'SHA256:another'));
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      expect(dana.vault.ownSignIns, hasLength(1));
    });

    test('a password that the option of the group switched off is not used in their place', () async {
      final password = testSecret();
      await given(
        shared: [
          const GroupEntry(id: 'folder', name: 'servers', ownSignIn: true),
          _host('web', group: 'servers', password: testSecret()),
        ],
      );
      await dana.vault.put(_ownSignIn(dana, 'web', password: password));
      final plan = MovePlan.of(dana.shared, dana.vault, const [], folder: FolderPlace.asNew('servers', dana.vault));
      expect(plan.copies.secrets, isEmpty);
      expect(plan.lostSecrets.map((secret) => secret.entryId), ['web']);
      await moves(plan);
      expect(dana.vault.hosts.single.password == password, isTrue);
    });

    test('a move asks again when such details came from another device meanwhile', () async {
      final web = _everyoneOnTheirOwn(_host('web'));
      await given(shared: [web]);
      final second = await world.secondDeviceOf(dana);
      final plan = MovePlan.of(dana.shared, dana.vault, [web]);
      await second.vault.put(_ownSignIn(dana, 'web', password: testSecret()));
      await second.sync();
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      expect(dana.vault.everything.whereType<OwnSignInForSharedHostEntry>(), hasLength(1));
      expect(dana.shared.hosts, hasLength(1));
    });

    test('the team would learn a password that the user also uses for such a host, so the plan names it', () async {
      final password = testSecret();
      final web = _host('web', password: password);
      await given(personal: [web], shared: [_everyoneOnTheirOwn(_host('db'))]);
      await dana.vault.put(_ownSignIn(dana, 'db', password: password));
      expect(toShared([web]).namesLeftBehind(_password(web)), ['db']);
    });

    test(
      'a group in the personal vault has no such option, and the plan says whose sign-in its password takes',
      () async {
        await given(
          shared: [
            GroupEntry(id: 'folder', name: 'servers', password: testSecret(), ownSignIn: true),
            _host('web', group: 'servers'),
          ],
        );
        final plan = MovePlan.of(dana.shared, dana.vault, const [], folder: FolderPlace.asNew('servers', dana.vault));
        expect(plan.hostsSigningInByFolder.map((host) => host.name), ['web']);
        await moves(plan);
        expect(dana.vault.groups.single.ownSignIn, isNull);
      },
    );

    test('a merge into such a group leaves a host its own password', () async {
      final password = testSecret();
      await given(
        personal: [_host('web', group: 'servers', password: password)],
        shared: const [GroupEntry(id: 'there', name: 'servers', ownSignIn: true)],
      );
      await moves(folderToShared('servers', merges: true));
      expect(SignIn.of(dana.shared, dana.shared.hostNamed('web')).password == password, isTrue);
    });
  });

  group('a host', () {
    test('goes to the shared vault with its password, its database, and its rule, and leaves nothing behind', () async {
      final web = _host('web', password: testSecret());
      const rule = PortForwardEntry(id: 'rule', name: 'panel', hostId: 'web', bindPort: 8080);
      final database = _database('db', 'web', password: testSecret());
      await given(personal: [web, rule, database]);
      await moves(toShared([web]));

      expect([dana.vault.hosts, dana.vault.forwards, dana.vault.databasesOn('web')], everyElement(isEmpty));
      final copy = dana.shared.hostNamed('web');
      expect(copy.password == web.password, isTrue);
      expect(dana.shared.forwards.single.hostId, copy.id);
      expect(dana.shared.databasesOn(copy.id).single.password == database.password, isTrue);

      await dana.sync();
      final second = await world.secondDeviceOf(dana);
      expect(second.vault.hosts, isEmpty);
      expect(second.shared.databasesOn(copy.id), hasLength(1));
    });

    test('comes back to the personal vault, and the team no longer has it', () async {
      final key = _key('key'), web = _host('web', keyId: 'key');
      await given(shared: [key, web]);
      await moves(MovePlan.of(dana.shared, dana.vault, [web]));
      expect([dana.shared.hosts, dana.shared.keys], everyElement(isEmpty));
      expect(dana.vault.keys.single.privateKey == key.privateKey, isTrue);
      expect(dana.vault.hostNamed('web').keyId, dana.vault.keys.single.id);
    });

    test('goes from one shared vault to another', () async {
      final web = _host('web', password: testSecret());
      await given(shared: [web]);
      await dana.teams.createSharedVault(dana.team.id, 'Customers');
      final [from, to] = [
        for (final name in ['Production', 'Customers']) dana.vault.sharedVaults.singleWhere((one) => one.name == name),
      ];
      await dana.vault.put(WorkspaceEntry(id: 'morning', name: 'morning', hostIds: [from.refTo('web')]));
      await moves(MovePlan.of(from, to, [web]));
      expect(from.hosts, isEmpty);
      expect(dana.vault.workspaces.single.hostIds, [to.refTo(to.hosts.single.id)]);
    });

    test('takes its history, logs, commands, and workspaces along', () async {
      final web = _host('web'), other = _host('other');
      final at = DateTime.utc(2026, 12, 1);
      await given(
        personal: [
          web,
          other,
          ConnectionLogEntry(id: 'past', label: 'ops@web', startedAt: at, hostId: 'web'),
          CommandHistoryEntry(id: 'commands', hostId: 'web', device: 'd', commands: [(command: 'uptime', at: 1)]),
          const WorkspaceEntry(id: 'morning', name: 'morning', hostIds: ['other', 'web']),
        ],
      );
      await moves(toShared([web]));
      final ref = dana.shared.refTo(dana.shared.hosts.single.id);
      expect(dana.vault.history.single.hostId, ref);
      expect(dana.vault.commandHistories.single.hostId, ref);
      expect(dana.vault.workspaces.single.hostIds, ['other', ref]);
    });

    test('is still found by a session that was open while it moved, and its commands are kept', () async {
      final web = _host('web');
      await given(personal: [web]);
      final commands = CommandStore(dana.vault);
      await moves(toShared([web]));
      commands.add('web', 'uptime');
      await commands.save();
      final ref = dana.shared.refTo(dana.shared.hosts.single.id);
      expect(dana.vault.commandHistories.single.hostId, ref);
      expect(commands.commands(hostId: ref).single.command, 'uptime');
      await moves(MovePlan.of(dana.shared, dana.vault, dana.shared.hosts));
      expect(dana.vault.placeOf('web')?.host.id, dana.vault.hosts.single.id);
      commands.dispose();
    });

    test('names the hosts that stay and sign in with the same password', () async {
      final folder = GroupEntry(id: 'folder', name: 'servers', password: testSecret());
      final web = _host('web', group: 'servers'), mail = _host('mail', group: 'servers');
      await given(personal: [folder, web, mail]);
      expect(toShared([web]).namesLeftBehind(_password(web)), ['mail']);
      expect(toShared([web, mail]).namesLeftBehind(_password(web)), isEmpty);
    });

    test('names a host that stays and has the same key under another name', () async {
      final key = _key('key');
      await given(
        personal: [
          key,
          KeyEntry(id: 'again', name: 'again', privateKey: key.privateKey, keyType: key.keyType),
          _host('web', keyId: 'key'),
          _host('mail', keyId: 'again'),
        ],
      );
      expect(toShared([dana.vault.hostNamed('web')]).namesLeftBehind(_privateKey(key)), ['mail']);
    });

    test('names the shared host that the owner opens with the same key under another name', () async {
      final key = _key('key'), again = KeyEntry(id: 'again', name: 'again', privateKey: key.privateKey);
      final web = _host('web', keyId: 'key');
      await given(personal: [key, again, web], shared: [_host('db')]);
      await dana.vault.rememberOwnKey(dana.shared, 'db', 'again');
      expect(toShared([web]).namesLeftBehind(_privateKey(key)), ['db']);
    });

    test('names what else stays and has the same password', () async {
      final same = testSecret();
      final web = _host('web', password: same);
      await given(
        personal: [
          web,
          _host('mail'),
          _database('db', 'mail', password: same),
          ProxyEntry(id: 'proxy', name: 'office', host: 'proxy.example.com', port: 8080, password: same),
        ],
      );
      expect(toShared([web]).namesLeftBehind(_password(web)).toSet(), {'mail', 'office'});
    });

    test('goes without the password that is not ticked, and the plan says that it is lost', () async {
      final web = _host('web', password: testSecret());
      await given(personal: [web]);
      final plan = toShared([web], unticked: {_password(web)});
      expect(plan.lostSecrets, [_password(web)]);
      await moves(plan);
      expect(dana.shared.hosts.single.password, isNull);
    });

    test('says which password is lost also when another host brings the same one', () async {
      final same = testSecret();
      final web = _host('web', password: same), other = _host('other', password: same);
      await given(personal: [web, other]);
      expect(toShared([web, other], unticked: {_password(web)}).lostSecrets, [_password(web)]);
    });

    test('brings the settings of the folder it leaves', () async {
      final folder = GroupEntry(id: 'folder', name: 'servers', username: 'root', password: testSecret(), port: 2222);
      await given(
        personal: [
          folder,
          _host('web', group: 'servers', username: ''),
        ],
      );
      await moves(toShared(dana.vault.hosts));
      final copy = dana.shared.hosts.single;
      expect((copy.group, copy.username, copy.port), ('', 'root', 2222));
      expect(copy.password == folder.password, isTrue);
      expect(dana.vault.groups, hasLength(1));
    });

    test('says which hosts stay without the jump host that moves', () async {
      final gate = _host('gate'), web = _host('web', jumpHostId: 'gate');
      await given(personal: [gate, web]);
      expect(toShared([gate]).staying.hosts, ['web']);
      expect(toShared([gate, web]).staying.isEmpty, isTrue);
    });

    test('has its jump host copied when only the host was chosen', () async {
      final gate = _host('gate'), web = _host('web', jumpHostId: 'gate');
      await given(personal: [gate, web]);
      final plan = toShared([web]);
      expect(plan.copiedAndStaying.map((entry) => entry.id), ['gate']);
      await moves(plan);
      expect(dana.vault.hosts.single.id, 'gate');
      expect(dana.shared.hostNamed('web').jumpHostId, dana.shared.hostNamed('gate').id);
    });
  });

  group('a key, an identity, or a proxy', () {
    test('that nothing else uses is deleted from the source, through the identity that held it', () async {
      final key = _key('key');
      final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', keyId: key.id);
      await given(
        personal: [
          key,
          identity,
          _host('web', identityId: identity.id),
        ],
      );
      await moves(toShared(dana.vault.hosts));
      expect([dana.vault.keys, dana.vault.identities], everyElement(isEmpty));
      expect(dana.shared.identities.single.keyId, dana.shared.keys.single.id);
    });

    test('that something else uses stays, and the plan names what uses it', () async {
      final key = _key('key');
      await given(
        personal: [
          key,
          _host('web', keyId: 'key'),
          _host('mail', keyId: 'key'),
        ],
      );
      final plan = toShared([dana.vault.hostNamed('web')]);
      expect(plan.namesLeftBehind(_privateKey(key)), ['mail']);
      expect(plan.copiedAndStaying.map((entry) => entry.id), ['key']);
      await moves(plan);
      expect(dana.vault.keys.single.id, 'key');
      expect(dana.shared.keys, hasLength(1));
    });

    test('whose private key is not ticked stays, and so does the identity that needs it', () async {
      final key = _key('key');
      final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', keyId: key.id);
      await given(
        personal: [
          key,
          identity,
          _host('web', identityId: identity.id),
        ],
      );
      await moves(toShared(dana.vault.hosts, unticked: {_privateKey(key)}));
      expect((dana.vault.keys.length, dana.vault.identities.length), (1, 1));
      expect(dana.shared.keys, isEmpty);
    });

    test('that the owner uses for a shared host stays', () async {
      final key = _key('key');
      await given(
        personal: [
          key,
          _host('web', keyId: 'key'),
        ],
        shared: [_host('db')],
      );
      await dana.vault.rememberOwnKey(dana.shared, 'db', 'key');
      final plan = toShared(dana.vault.hosts);
      expect(plan.namesLeftBehind(_privateKey(key)), ['db']);
      await moves(plan);
      expect(dana.vault.keys, hasLength(1));
    });

    test('that the owner signs in with on a shared host stays, as does the identity that holds it', () async {
      final key = _key('key');
      const identity = IdentityEntry(id: 'who', name: 'who', username: 'dana', keyId: 'key');
      await given(
        personal: [
          key,
          identity,
          _host('web', identityId: 'who'),
        ],
        shared: [_everyoneOnTheirOwn(_host('db'))],
      );
      await dana.vault.put(_ownSignIn(dana, 'db', identityId: 'who'));
      final plan = toShared([dana.vault.hostNamed('web')]);
      expect(plan.namesLeftBehind(_privateKey(key)), contains('who'));
      await moves(plan);
      expect([dana.vault.identities, dana.vault.keys], everyElement(hasLength(1)));
    });

    test('stays while another host offers all keys to its server', () async {
      final key = _key('key');
      await given(
        personal: [
          key,
          _host('web', keyId: 'key'),
          _host('build', agentForwarding: true),
        ],
      );
      await moves(toShared([dana.vault.hostNamed('web')]));
      expect(dana.vault.keys, hasLength(1));
    });

    test('that the target has already is used again', () async {
      final key = _key('key');
      final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', keyId: key.id);
      await given(
        personal: [
          key,
          identity,
          _host('web', identityId: identity.id),
          _host('mail', identityId: identity.id),
        ],
      );
      await moves(toShared([dana.vault.hostNamed('web')]));
      await moves(toShared([dana.vault.hostNamed('mail')]));
      expect((dana.shared.keys.length, dana.shared.identities.length), (1, 1));
      expect({for (final host in dana.shared.hosts) host.identityId}, {dana.shared.identities.single.id});
      expect([dana.vault.keys, dana.vault.identities], everyElement(isEmpty));
    });
  });

  group('a folder', () {
    test('moves as it is, with its settings, its folders, and what it got from the folder above it', () async {
      final outer = GroupEntry(id: 'outer', name: 'work', username: 'root', password: testSecret(), port: 2222);
      const folder = GroupEntry(id: 'folder', name: 'work/servers', env: {'STAGE': 'live'});
      const inner = GroupEntry(id: 'inner', name: 'work/servers/db', port: 2200);
      await given(
        personal: [
          outer,
          folder,
          inner,
          _host('web', group: 'work/servers', username: ''),
          _host('pg', group: 'work/servers/db', username: ''),
          _host('mail', group: 'work'),
        ],
      );
      final before = {
        for (final name in ['web', 'pg'])
          name: (
            SignIn.of(dana.vault, dana.vault.hostNamed(name)).username,
            portOf(dana.vault, dana.vault.hostNamed(name)),
          ),
      };
      await moves(folderToShared('work/servers'));
      expect(dana.vault.groupNames, {'work'});
      expect(dana.vault.hosts.single.name, 'mail');
      expect(dana.shared.groupNames, {'servers', 'servers/db'});
      final web = dana.shared.hostNamed('web'), pg = dana.shared.hostNamed('pg');
      expect((web.group, pg.group, web.username, web.password), ('servers', 'servers/db', '', null));
      for (final host in [web, pg]) {
        final signIn = SignIn.of(dana.shared, host);
        expect((signIn.username, portOf(dana.shared, host)), before[host.name]);
        expect(signIn.password == outer.password, isTrue);
      }
      expect(GroupSettings.of(dana.shared, 'servers').env, {'STAGE': 'live'});
    });

    test('keeps the identity of the folder above it as one identity', () async {
      final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', password: testSecret());
      await given(
        personal: [
          identity,
          const GroupEntry(id: 'outer', name: 'work', identityId: 'identity'),
          _host('web', group: 'work/servers', username: ''),
        ],
      );
      await moves(folderToShared('work/servers'));
      expect(dana.shared.groups.single.identityId, dana.shared.identities.single.id);
      expect(SignIn.of(dana.shared, dana.shared.hosts.single).username, 'deploy');
      expect(dana.vault.identities, hasLength(1));
    });

    test('keeps a user name of its own over the identity of the folder above it', () async {
      final identity = IdentityEntry(id: 'identity', name: 'deploy', username: 'deploy', password: testSecret());
      await given(
        personal: [
          identity,
          const GroupEntry(id: 'outer', name: 'work', identityId: 'identity'),
          const GroupEntry(id: 'folder', name: 'work/servers', username: 'admin'),
          _host('web', group: 'work/servers', username: ''),
        ],
      );
      await moves(folderToShared('work/servers'));
      final signIn = SignIn.of(dana.shared, dana.shared.hosts.single);
      expect(signIn.username, 'admin');
      expect(signIn.password == identity.password, isTrue);
    });

    test('gets a number when the name is taken and it stays a folder of its own', () async {
      await given(
        personal: [_host('web', group: 'servers')],
        shared: [_host('mail', group: 'Servers')],
      );
      expect(FolderPlace.isTaken('servers', dana.shared), isTrue);
      await moves(folderToShared('servers'));
      expect({for (final host in dana.shared.hosts) host.name: host.group}, {'mail': 'Servers', 'web': 'servers (2)'});
    });

    test('merges into the folder there, and its settings go into each host', () async {
      final folder = GroupEntry(id: 'folder', name: 'servers', username: 'root', password: testSecret());
      const theirs = GroupEntry(id: 'theirs', name: 'Servers', username: 'deploy');
      await given(
        personal: [
          folder,
          _host('web', group: 'servers/live', username: ''),
        ],
        shared: [
          theirs,
          _host('mail', group: 'Servers/Live'),
        ],
      );
      final plan = folderToShared('servers', merges: true);
      expect(plan.lostSecrets, isEmpty);
      await moves(plan);
      final web = dana.shared.hostNamed('web');
      expect((web.group, web.username), ('Servers/Live', 'root'));
      expect(web.password == folder.password, isTrue);
      expect(dana.shared.groups.single.username, 'deploy');
      expect([dana.vault.hosts, dana.vault.groups], everyElement(isEmpty));
    });

    test('keeps its own way to the server when the folder there has another', () async {
      final theirs = GroupEntry(
        id: 'theirs',
        name: 'servers',
        username: 'deploy',
        password: testSecret(),
        port: 2222,
        jumpHostId: 'gate',
        startupSnippetId: 'hello',
        agentForwarding: true,
        allowOldAlgorithms: true,
        mosh: true,
        charset: TerminalCharset.latin1,
        telnetPort: 2323,
      );
      await given(
        personal: [_host('web', group: 'servers')],
        shared: [
          theirs,
          _host('gate'),
          const SnippetEntry(id: 'hello', name: 'hello', command: 'uptime'),
        ],
      );
      final plan = folderToShared('servers', merges: true);
      expect(plan.hostsSigningInByFolder.map((host) => host.name), ['web']);
      await moves(plan);
      final web = dana.shared.hostNamed('web');
      final settings = SessionSettings.of(dana.shared, web);
      expect((portOf(dana.shared, web), startupSnippetIdOf(dana.shared, web)), (22, null));
      expect(isReachedDirectly(dana.shared, web), isTrue);
      expect([settings.agentForwarding, settings.allowOldAlgorithms, settings.mosh], everyElement(isFalse));
      expect(settings.charset, TerminalCharset.utf8);
    });

    test('runs its own Mosh command, and no snippet in place of one that was deleted', () async {
      const theirs = GroupEntry(
        id: 'theirs',
        name: 'servers',
        startupSnippetId: 'hello',
        mosh: true,
        moshCommand: 'mosh-server new -p 7000',
      );
      final web = _host('web', group: 'servers').changedBy({'own_mosh': true, 'startup_snippet_id': 'deleted'});
      await given(
        personal: [web],
        shared: [
          theirs,
          const SnippetEntry(id: 'hello', name: 'hello', command: 'uptime'),
        ],
      );
      await moves(folderToShared('servers', merges: true));
      final moved = dana.shared.hosts.single;
      expect(SessionSettings.of(dana.shared, moved).moshCommand, defaultMoshCommand);
      expect(dana.shared.entry<SnippetEntry>(startupSnippetIdOf(dana.shared, moved)), isNull);
    });

    test('connects directly when its folder used a relay agent, not through the proxy of the folder above', () async {
      await given(
        personal: [
          const ProxyEntry(id: 'proxy', name: 'office', host: 'proxy.example.com', port: 1080),
          const RelayEntry(id: 'relay', name: 'agent', agentId: 'agent'),
          const GroupEntry(id: 'outer', name: 'servers', proxyId: 'proxy'),
          const GroupEntry(id: 'inner', name: 'servers/live', proxyId: 'relay'),
          const GroupEntry(id: 'broken', name: 'servers/old', proxyId: 'deleted'),
          _host('web', group: 'servers/live'),
          _host('old', group: 'servers/old'),
          _host('mail', group: 'servers'),
        ],
      );
      final plan = folderToShared('servers');
      expect(plan.copies.leftOut.single.entry.id, 'relay');
      expect(plan.copies.withoutTheirRoute.map((host) => host.name), ['old']);
      await moves(plan);
      for (final name in ['web', 'old']) {
        expect(ProxyChoice.of(dana.shared, dana.shared.hostNamed(name)).isNone, isTrue);
      }
      expect(ProxyChoice.of(dana.shared, dana.shared.hostNamed('mail')).proxy?.name, 'office');
    });

    test('runs no snippet of the folder above in place of one that was deleted from its own folder', () async {
      await given(
        personal: [
          const SnippetEntry(id: 'hello', name: 'hello', command: 'uptime'),
          const GroupEntry(id: 'outer', name: 'servers', startupSnippetId: 'hello'),
          const GroupEntry(id: 'inner', name: 'servers/live', startupSnippetId: 'deleted'),
          _host('web', group: 'servers/live'),
        ],
      );
      await moves(folderToShared('servers'));
      final moved = dana.shared.hosts.single;
      expect(dana.shared.entry<SnippetEntry>(startupSnippetIdOf(dana.shared, moved)), isNull);
      expect(dana.shared.snippets, hasLength(1));
    });

    test('asks again when the folder to merge into is gone, so that its password is not lost', () async {
      final folder = GroupEntry(id: 'folder', name: 'servers', password: testSecret());
      await given(
        personal: [
          folder,
          _host('web', group: 'servers'),
        ],
        shared: [_host('mail', group: 'servers')],
      );
      final plan = folderToShared('servers', merges: true);
      await dana.shared.putAll(const [], deleting: [dana.shared.hosts.single.id]);
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      await moves(plan.onLatest());
      expect(dana.shared.groups.single.password == folder.password, isTrue);
    });

    test('asks again when the password it got from an identity changed', () async {
      final identity = IdentityEntry(id: 'who', name: 'who', username: 'root', password: testSecret());
      const folder = GroupEntry(id: 'folder', name: 'servers', identityId: 'who');
      final web = _host('web', group: 'servers');
      await given(personal: [identity, folder, web]);
      final plan = toShared([web]);
      await dana.vault.put(IdentityEntry(id: 'who', name: 'who', username: 'root', password: testSecret()));
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      expect(dana.shared.hosts, isEmpty);
    });

    test('says which hosts would sign in with the password of the folder', () async {
      final folder = GroupEntry(id: 'folder', name: 'servers', password: testSecret());
      final web = _host('web', group: 'servers', password: testSecret()), mail = _host('mail', group: 'servers');
      await given(personal: [folder, web, mail]);
      expect(folderToShared('servers').hostsSigningInByFolder, isEmpty);
      final plan = folderToShared('servers', unticked: {_password(web)});
      expect(plan.hostsSigningInByFolder.map((host) => host.name), ['web']);
      final without = folderToShared('servers', unticked: {_password(web), _password(folder)});
      expect(without.hostsSigningInByFolder, isEmpty);
    });

    test('says when a host would sign in with the password of a folder above its own', () async {
      final outer = GroupEntry(id: 'outer', name: 'servers', password: testSecret());
      final inner = GroupEntry(id: 'inner', name: 'servers/live', password: testSecret());
      await given(
        personal: [
          outer,
          inner,
          _host('web', group: 'servers/live'),
        ],
      );
      final plan = folderToShared('servers', unticked: {_password(inner)});
      expect(plan.hostsSigningInByFolder.map((host) => host.name), ['web']);
    });
  });

  group('nothing leaves the source', () {
    late HostEntry web;

    setUp(() async {
      web = _host('web', password: testSecret());
      await given(personal: [web]);
    });

    void staysInSource() => expect(dana.vault.hosts.single.password == web.password, isTrue);

    test('without the server, and nothing is copied', () async {
      dana.own.offline = true;
      expect(await toShared([web]).carryOut(), MoveOutcome.notStarted);
      staysInSource();
      expect(dana.shared.hosts, isEmpty);
    });

    test('when the server is lost before the copies reach it', () async {
      final plan = toShared([web]);
      world.server.before = (call) {
        if (call == 'POST vault records') throw http.ClientException('the connection was lost');
      };
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      staysInSource();
      expect(dana.shared.hosts, hasLength(1));
    });

    test('when the host changed since the plan was shown', () async {
      final plan = toShared([web]);
      await dana.vault.put(web.copyWith(name: 'web-1'));
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      staysInSource();
      expect(dana.shared.hosts, isEmpty);
      await moves(plan.onLatest());
      expect(dana.shared.hosts.single.name, 'web-1');
    });

    test('when another device changed the host and this one learns it now', () async {
      final second = await world.secondDeviceOf(dana);
      final plan = toShared([web]);
      await second.vault.put(web.copyWith(name: 'web-1'));
      await second.sync();
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      expect(dana.vault.hosts.single.name, 'web-1');
    });

    test('when the host changes while the copies are sent', () async {
      final plan = toShared([web]);
      world.server.before = (call) {
        if (call == 'POST vault records') dana.vault.put(web.copyWith(name: 'web-1')).ignore();
      };
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      staysInSource();
    });

    test('when the personal copies did not reach the server', () async {
      await moves(toShared([web]));
      await dana.sync();
      final plan = MovePlan.of(dana.shared, dana.vault, dana.shared.hosts);
      dana.own.duringPush = () async => throw http.ClientException('the connection was lost');
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      expect(dana.shared.hosts.single.password == web.password, isTrue);
    });

    test('when another host starts to offer the key that would be deleted', () async {
      final key = _key('key'), keyed = _host('keyed', keyId: 'key'), other = _host('other');
      await given(personal: [key, keyed, other]);
      final plan = toShared([keyed]);
      expect(plan.unusedAfterwards, [key]);
      world.server.before = (call) {
        if (call == 'POST vault records') dana.vault.put(_host('other', agentForwarding: true)).ignore();
      };
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      expect(dana.vault.keys, hasLength(1));
    });

    for (final (what, theirs) in <(String, VaultEntry)>[
      ('a folder with the same name', const GroupEntry(id: 'theirs', name: 'servers', username: 'deploy')),
      ('a host in a folder with the same name', _host('theirs', group: 'servers')),
    ]) {
      test('when somebody else makes $what meanwhile', () async {
        await given(
          personal: [
            const GroupEntry(id: 'folder', name: 'servers', username: 'root'),
            _host('db', group: 'servers'),
          ],
        );
        final plan = folderToShared('servers');
        world.server.before = (call) {
          if (call == 'POST vault records') {
            world.server.before = null;
            dana.shared.put(theirs).ignore();
          }
        };
        expect(await plan.carryOut(), MoveOutcome.unfinished);
        expect(dana.vault.groups, hasLength(1));
      });
    }

    test('when somebody deletes the same key in the target while the copies are sent', () async {
      final key = _key('key'), keyed = _host('keyed', keyId: 'key');
      await given(personal: [key, keyed], shared: [_host('mail')]);
      final noam = await world.person(noamId, 'noam');
      await dana.add(noam, TeamRole.editor);
      await dana.shared.put(key);
      await dana.sync();
      await noam.sync();
      final refresh = dana.vault.refreshNow!;
      var refreshed = 0;
      dana.vault.refreshNow = () async {
        final fresh = await refresh();
        if (++refreshed == 2) {
          await noam.shared.putAll(const [], deleting: [noam.shared.keys.single.id]);
          await noam.sync();
        }
        return fresh;
      };
      expect(await toShared([keyed]).carryOut(), MoveOutcome.unfinished);
      expect(dana.vault.keys, hasLength(1));
    });

    test('when a newer version wrote the identity that the host signs in with', () async {
      const identity = UnknownEntry(id: 'who', type: IdentityEntry.recordType, data: {'name': 'who'}, schema: 99);
      final keyed = _host('keyed', identityId: 'who');
      await given(personal: [identity, keyed]);
      expect(toShared([keyed]).block?.entries.single.id, 'who');
    });

    test('when a cloud account is linked to its folder meanwhile', () async {
      await given(
        personal: [
          const GroupEntry(id: 'folder', name: 'servers'),
          _host('db', group: 'servers'),
        ],
      );
      final plan = folderToShared('servers');
      const link = CloudLinkEntry(id: 'link', provider: CloudProvider.hetzner, groupId: 'folder', hostIdSeed: 'link');
      world.server.before = (call) {
        if (call == 'POST vault records') dana.vault.put(link).ignore();
      };
      expect(await plan.carryOut(), MoveOutcome.unfinished);
      expect(dana.vault.groups, hasLength(1));
    });

    test('when a newer version wrote a host into the folder, or the folder itself', () async {
      const host = UnknownEntry(id: 'newer', type: HostEntry.recordType, data: {'group': 'servers/live'}, schema: 99);
      const folder = UnknownEntry(id: 'above', type: GroupEntry.recordType, data: {'name': 'office'}, schema: 99);
      await given(
        personal: [
          host,
          folder,
          _host('db', group: 'servers'),
          _host('desk', group: 'office/north'),
        ],
      );
      expect(folderToShared('servers').block?.entries.single.id, 'newer');
      expect(toShared([dana.vault.hostNamed('desk')]).block?.entries.single.id, 'above');
      expect(toShared([dana.vault.hostNamed('db')]).block, isNull);
    });

    test('when a newer version wrote a database of the host, or the folder above it', () async {
      const database = UnknownEntry(id: 'db', type: 'database', data: {'host_id': 'web'}, schema: 99);
      await dana.vault.put(database);
      expect(toShared([web]).block?.entries.single.id, 'db');
      await dana.vault.putAll([
        VaultEntry.fromJson('outer', GroupEntry.recordType, const {'name': 'outer', 'from_the_future': 1}),
        const GroupEntry(id: 'inner', name: 'outer/inner'),
        _host('deep', group: 'outer/inner'),
      ]);
      expect(folderToShared('outer/inner').block?.entries.single.id, 'outer');
    });

    test('when a newer version wrote something into the host', () async {
      final newer = VaultEntry.fromJson('web', HostEntry.recordType, {...web.dataJson(), 'from_the_future': 1});
      await dana.vault.put(newer);
      final plan = toShared([dana.vault.hosts.single]);
      expect((plan.block?.reason, plan.isPossible), (MoveObstacle.newerVersion, false));
      expect(await plan.carryOut(), MoveOutcome.changedMeanwhile);
      staysInSource();
    });
  });

  test('nothing moves into or out of a shared vault that is only read', () async {
    await given(shared: [_host('web')]);
    final noam = await world.person(noamId, 'noam');
    await dana.add(noam, TeamRole.reader);
    final plan = MovePlan.of(noam.shared, noam.vault, noam.shared.hosts);
    expect(plan.isPossible, isFalse);
    await noam.vault.put(_host('own'));
    expect(await MovePlan.of(noam.vault, noam.shared, noam.vault.hosts).carryOut(), MoveOutcome.notStarted);
    expect(noam.vault.hosts, hasLength(1));
  });
}

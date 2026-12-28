import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/biometric.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/when_unlocked.dart';

import 'fake_device_keys.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';

class _TargetsOnly extends FakeConnector {
  final targets = <ConnectionTarget>[];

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
    targets.add(target);
    throw const ConnectException(ConnectProblem.unreachable);
  }
}

KeyEntry fromAnotherDevice() => KeyEntry(
  id: 'pixel-key',
  name: 'Pixel key',
  deviceKey: const DeviceKey(id: 'pixel-chip', device: 'Pixel 9'),
  keyType: 'ecdsa-sha2-nistp256',
  fingerprint: 'SHA256:3kDbQ0yq8pZs1m8o5kqf2m5bN7r0A9dEo6wQz1cX4sY',
  publicKey: publicKeyOf(EcPlatformKey()),
);

HostEntry webHost({String? password, String? jumpHostId, bool? agentForwarding}) => HostEntry(
  id: 'web',
  name: 'web',
  host: 'web.test',
  username: 'deploy',
  auth: HostAuth.key,
  keyId: 'pixel-key',
  password: password,
  jumpHostId: jumpHostId,
  agentForwarding: agentForwarding,
);

void main() {
  late FakeChips chips;
  late _TargetsOnly connector;
  setUp(() {
    chips = FakeChips();
    connector = _TargetsOnly();
  });

  Future<Shell> start(
    WidgetTester tester, {
    List<HostEntry> hosts = const [],
    List<VaultEntry> entries = const [],
  }) async {
    final shell = await Shell.start(tester, hosts: hosts, connector: connector, deviceKeyChips: chips);
    await tester.runAsync(() => shell.vault.putAll(entries));
    await shell.settle();
    return shell;
  }

  Future<KeyEntry> createHere(Shell shell, String name) async {
    KeyEntry? created;
    DeviceKeys.of(shell.vault).create(name).then((key) => created = key).ignore();
    await shell.until(() => created != null, 'the key to be created');
    await shell.settle();
    return created!;
  }

  testWidgets('a key is created on the Keys page, says where it stays, and offers nothing that would copy it', (
    tester,
  ) async {
    final shell = await start(tester);
    await shell.tap('nav-keys');
    await shell.tap('addKey');
    await shell.tap('createDeviceKeyChoice');
    expect(find.textContaining('Keep another way into your servers'), findsOneWidget);
    await shell.tap('createDeviceKey');
    expect(shell.vault.keys, isEmpty, reason: 'it needs a name');
    await tester.enterText(shell.key('keyName'), 'This laptop');

    chips.next = BiometricFailure.failed;
    await shell.tap('createDeviceKey');
    expect(find.text('The key was not created. Try again.'), findsOneWidget);
    expect(shell.vault.keys, isEmpty);

    chips.next = BiometricFailure.unprotected;
    await shell.tap('createDeviceKey');
    expect(find.textContaining('no secure hardware for keys'), findsOneWidget);
    expect(shell.vault.keys, isEmpty);

    await shell.tap('createDeviceKey');
    await shell.until(() => !shell.shows('createDeviceKey'), 'the key to be saved');
    expect(shell.vault.keys.single.name, 'This laptop');
    expect(find.text('Stays on this device'), findsOneWidget);

    await shell.tap('keyMenu-This laptop');
    expect(shell.shows('copyPublicKey') || find.text('Copy public key').evaluate().isNotEmpty, isTrue);
    for (final hidden in ['exportKey', 'replaceKey']) {
      expect(shell.shows(hidden), isFalse, reason: hidden);
    }
    await shell.back();
  });

  testWidgets('a device that cannot keep keys does not offer them', (tester) async {
    chips.enrolled = false;
    final shell = await start(tester);
    await shell.tap('nav-keys');
    await shell.tap('addKey');
    expect(shell.shows('createDeviceKeyChoice'), isFalse);
    await shell.back();
    chips.enrolled = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await shell.settle();
    await shell.tap('addKey');
    expect(shell.shows('createDeviceKeyChoice'), isTrue, reason: 'a fingerprint was added meanwhile');
  });

  testWidgets('a key of another device and one that was destroyed say so, and cannot be installed', (tester) async {
    final shell = await start(tester, entries: [fromAnotherDevice()]);
    await createHere(shell, 'Laptop');
    chips.keys.clear();
    await shell.tap('nav-keys');
    expect(find.text('Not on this device. Created on Pixel 9.'), findsOneWidget);
    expect(find.textContaining('This key no longer works.'), findsOneWidget);
    for (final name in ['Pixel key', 'Laptop']) {
      await shell.tap('keyMenu-$name');
      expect(shell.shows('installKey'), isFalse, reason: name);
      await shell.back();
    }
  });

  testWidgets('a host whose key is on another device says why, and signs in another way without saving anything', (
    tester,
  ) async {
    final shell = await start(tester, hosts: [webHost()], entries: [fromAnotherDevice()]);
    await shell.tap('host-web');
    expect(
      find.text('The key Pixel key was created on Pixel 9 and cannot be used here. Sign in another way.'),
      findsOneWidget,
    );
    expect(connector.targets, isEmpty, reason: 'nothing here can sign in');
    final typed = testSecret();
    await tester.enterText(shell.key('askPassword'), typed);
    await shell.tap('signInConnect');
    expect((connector.targets.single.password, connector.targets.single.usesKey), (typed, false));
    final host = shell.vault.entry<HostEntry>('web')!;
    expect((host.keyId, host.password), ('pixel-key', null));
  });

  testWidgets('that host is offered the keys this device does hold, and its saved password too', (tester) async {
    final saved = testSecret();
    final shell = await start(
      tester,
      hosts: [webHost(password: saved)],
      entries: [fromAnotherDevice()],
    );
    final names = <String>[];
    for (final name in ['A', 'B', 'C', 'D']) {
      names.add((await createHere(shell, name)).publicKey!);
    }
    await shell.tap('host-web');
    final target = connector.targets.single;
    expect(target.signers.map((signer) => signer.publicKey), names.take(3), reason: 'a server refuses many tries');
    expect((target.password, target.privateKey, target.certificate), (saved, null, null));
  });

  testWidgets('a host signs in with the key it uses, also on the way to another host, and never lends it', (
    tester,
  ) async {
    final shell = await start(tester);
    final key = await createHere(shell, 'Laptop');
    await createHere(shell, 'Spare');
    await tester.runAsync(
      () => shell.vault.putAll([
        webHost(jumpHostId: 'gate', agentForwarding: true).copyWith(keyId: () => key.id),
        HostEntry(id: 'gate', name: 'gate', host: 'gate.test', username: 'ops', auth: HostAuth.key, keyId: key.id),
      ]),
    );
    await shell.settle();
    await shell.tap('host-web');
    final target = connector.targets.single;
    expect(target.signers.map((signer) => signer.publicKey), [key.publicKey]);
    expect(target.jump!.signers.map((signer) => signer.publicKey), [key.publicKey]);
    expect(target.agentKeys, isEmpty);
    expect(chips.prompts, isEmpty, reason: 'nothing is asked before the server wants the key');
  });

  testWidgets('a key that was destroyed offers no other key by itself', (tester) async {
    final shell = await start(tester);
    final key = await createHere(shell, 'Laptop');
    await createHere(shell, 'Spare');
    chips.keys.remove(key.deviceKey!.id);
    await tester.runAsync(() => shell.vault.put(webHost().copyWith(keyId: () => key.id)));
    await shell.settle();
    await shell.tap('host-web');
    expect(find.textContaining('This key no longer works.'), findsOneWidget);
    expect(connector.targets, isEmpty);

    await tester.tap(find.text('Key'));
    await shell.settle();
    await shell.tap('signInConnect');
    expect(find.textContaining('This key no longer works.'), findsNWidgets(2), reason: 'the chosen key says so too');
    expect(connector.targets, isEmpty);
    await tester.tap(shell.key('signInKey'));
    await shell.settle();
    await tester.tap(find.textContaining('Spare').last);
    await shell.settle();
    await shell.tap('signInConnect');
    expect(connector.targets.single.signers, hasLength(1));
  });

  testWidgets('erasing the vault says how many keys it destroys', (tester) async {
    final shell = await start(tester);
    await createHere(shell, 'Laptop');
    await shell.tap('nav-settings');
    await shell.tap('settings-security');
    await shell.tap('openErase');
    expect(find.textContaining('1 key exists only on this device'), findsOneWidget);
    await tester.enterText(shell.key('eraseWord'), 'erase');
    await shell.settle();
    chips.answers = false;
    await shell.tap('eraseVault');
    expect(find.textContaining('This device cannot check the key right now'), findsOneWidget);
    expect((shell.vault.isUnlocked, chips.keys.length), (true, 1), reason: 'neither goes without the other');
    chips.answers = true;
    await shell.tap('eraseVault');
    await shell.until(() => shell.vault.status == VaultStatus.missing, 'the vault to be erased');
    expect(chips.keys, isEmpty);
  });

  testWidgets('Windows names Windows Hello', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final shell = await start(tester);
      await shell.tap('nav-keys');
      await shell.tap('addKey');
      await shell.tap('createDeviceKeyChoice');
      expect(find.textContaining('Every connection asks for Windows Hello'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

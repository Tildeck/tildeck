import 'dart:async';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/platform/security_keys.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/security_key_pair.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/models.dart';

import 'fake_security_keys.dart';
import 'shell_harness.dart';
import 'test_secrets.dart';

class _SigningConnector extends FakeConnector {
  final signed = <ConnectionTarget>[];
  final refused = <ConnectionTarget>[];
  var closed = Completer<void>();

  Future<Uint8List> sign(ConnectionTarget target, {bool forwarded = false}) => useSecurityKey!(
    openPrivateKey(target.privateKey!) as SecurityKeyPair,
    SignRequest(server: target.label, data: Uint8List.fromList([1, 2, 3]), closed: closed.future, forwarded: forwarded),
  );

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
    if (askToSign == null || !askUser) throw const ConnectException(ConnectProblem.keyNotConfirmed, null, null, false);
    try {
      await askToSign(() => sign(target)) ?? (throw const SignerException(ConnectProblem.keyNotConfirmed));
    } on SignerException catch (e) {
      refused.add(target);
      throw ConnectException(e.problem, null, null, false);
    }
    signed.add(target);
    throw const ConnectException(ConnectProblem.unreachable, null, null, false);
  }
}

void main() {
  late FakeSecurityKeys keys;
  late _SigningConnector connector;
  setUp(() {
    keys = FakeSecurityKeys();
    connector = _SigningConnector();
  });

  const waitForUsb = 'Plug the security key in. When it blinks, touch it.';

  Future<Shell> start(WidgetTester tester) =>
      Shell.start(tester, hosts: const [], connector: connector, securityKeys: keys);

  HostEntry host(String name, {bool? agentForwarding}) => HostEntry(
    id: name,
    name: name,
    host: '$name.test',
    username: 'deploy',
    auth: HostAuth.key,
    keyId: 'yubi',
    agentForwarding: agentForwarding,
  );

  Future<SecurityKeyPair> withKey(Shell shell, List<HostEntry> hosts, {bool needsPin = false}) async {
    final key = await keys.newKey(SecurityKeyKind.ed25519, needsPin: needsPin);
    await shell.tester.runAsync(
      () => shell.vault.putAll([
        KeyEntry(id: 'yubi', name: 'YubiKey', privateKey: key.toPem(), keyType: key.kind.type),
        ...hosts,
      ]),
    );
    await shell.settle();
    return key;
  }

  Future<void> openCreator(Shell shell, String name) async {
    await shell.tap('nav-keys');
    await shell.tap('addKey');
    await shell.tap('createOnSecurityKeyChoice');
    await shell.tester.enterText(shell.key('keyName'), name);
  }

  testWidgets('a key is created on the Keys page with a touch', (tester) async {
    final shell = await start(tester);
    keys.waitingForTouch = Completer();
    await openCreator(shell, 'My YubiKey');
    await shell.tap('createOnSecurityKey');
    expect(find.text('To create the key'), findsOneWidget);
    expect(find.text(waitForUsb), findsOneWidget);
    keys.waitingForTouch!.complete();
    await shell.until(() => shell.vault.keys.isNotEmpty, 'the key to be saved');
    await shell.settle();

    final entry = shell.vault.keys.single;
    expect((entry.name, entry.keyType), ('My YubiKey', 'sk-ssh-ed25519@openssh.com'));
    final pair = openPrivateKey(entry.privateKey!) as SecurityKeyPair;
    expect((pair.needsTouch, pair.needsPin, pair.comment), (true, false, 'My YubiKey'));
    expect(shell.shows('createOnSecurityKey'), isFalse);
  });

  testWidgets('a key that asks for the PIN is created with it, after a wrong one', (tester) async {
    keys.pin = testCode();
    final shell = await start(tester);
    await openCreator(shell, 'Work');
    await tester.tap(find.text('ECDSA'));
    await shell.settle();
    await shell.tap('securityKeyAsksPin');
    await shell.tap('createOnSecurityKey');

    FilledButton go() => tester.widget(shell.key('continueSecurityKey'));
    expect(keys.requests, isEmpty);
    await tester.enterText(shell.key('securityKeyPin'), '123');
    await tester.pump();
    expect(go().onPressed, isNull, reason: 'a PIN has at least 4 characters');
    await tester.enterText(shell.key('securityKeyPin'), otherCode(keys.pin!));
    await tester.pump();
    await shell.tap('continueSecurityKey');
    expect(find.text('Wrong PIN. 7 tries left.'), findsOneWidget);
    expect(tester.widget<TextField>(shell.key('securityKeyPin')).controller!.text, isEmpty);
    await tester.enterText(shell.key('securityKeyPin'), keys.pin!);
    await tester.pump();
    await shell.tap('continueSecurityKey');
    await shell.until(() => shell.vault.keys.isNotEmpty, 'the key to be saved');

    final pair = openPrivateKey(shell.vault.keys.single.privateKey!) as SecurityKeyPair;
    expect((pair.kind, pair.needsPin), (SecurityKeyKind.ecdsa, true));
    await shell.settle();
  });

  testWidgets('a security key with a PIN of its own is asked for it even when the switch is off', (tester) async {
    keys.pin = testCode();
    final shell = await start(tester);
    await openCreator(shell, 'Plain');
    await shell.tap('createOnSecurityKey');
    await tester.enterText(shell.key('securityKeyPin'), keys.pin!);
    await tester.pump();
    await shell.tap('continueSecurityKey');
    await shell.until(() => shell.vault.keys.isNotEmpty, 'the key to be saved');
    expect((openPrivateKey(shell.vault.keys.single.privateKey!) as SecurityKeyPair).needsPin, isFalse);
    await shell.settle();
  });

  testWidgets('leaving while the key waits for a touch creates nothing', (tester) async {
    final shell = await start(tester);
    keys.waitingForTouch = Completer();
    await openCreator(shell, 'Never');
    await shell.tap('createOnSecurityKey');
    await shell.tap('cancelSecurityKey');
    expect(keys.cancelled, 1);
    expect(shell.vault.keys, isEmpty);
    expect(tester.widget<TextFormField>(shell.key('keyName')).controller!.text, 'Never');
  });

  testWidgets('a server that asks for a signature while a key is created waits for its turn', (tester) async {
    final shell = await start(tester);
    final existing = await withKey(shell, [host('web')]);
    keys.waitingForTouch = Completer();
    await openCreator(shell, 'New');
    await shell.tap('createOnSecurityKey');
    connector
        .sign(
          ConnectionTarget(host: 'web.test', port: 22, username: 'deploy', privateKey: existing.toPem()),
          forwarded: true,
        )
        .ignore();
    await shell.settle();
    expect(shell.key('securityKeyDialog'), findsOneWidget);
    expect(keys.requests, ['create']);
    expect(keys.cancelled, 0);
    keys.waitingForTouch!.complete();
    await shell.until(() => shell.vault.keys.length == 2, 'the key to be saved');
    await shell.settle();
    expect(find.textContaining('asks to sign with a key on your security key'), findsOneWidget);
    await shell.tap('continueSecurityKey');
    expect(keys.requests, ['create', 'sign']);
  });

  testWidgets('a signature that waited behind a creation is not asked for over the lock screen', (tester) async {
    final shell = await start(tester);
    final existing = await withKey(shell, [host('web')]);
    keys.waitingForTouch = Completer();
    await openCreator(shell, 'New');
    await shell.tap('createOnSecurityKey');
    final target = ConnectionTarget(host: 'web.test', username: 'deploy', privateKey: existing.toPem());
    connector.sign(target).ignore();
    await shell.settle();
    await shell.lock();
    expect(shell.shows('securityKeyDialog'), isFalse);
    expect(keys.requests, ['create']);
    await shell.unlock();
    expect(shell.shows('securityKeyDialog'), isFalse, reason: 'the sign-in that asked was refused when it locked');
  });

  testWidgets('a touch that is no longer waited for ends before the next one starts', (tester) async {
    final shell = await start(tester);
    final key = await withKey(shell, const []);
    ConnectionTarget to(String name) =>
        ConnectionTarget(host: '$name.test', username: 'deploy', privateKey: key.toPem());
    keys.waitingForTouch = Completer();
    connector.sign(to('one')).ignore();
    final first = connector.closed;
    connector.closed = Completer();
    connector.sign(to('two')).ignore();
    await shell.settle();
    first.complete();
    await shell.settle();
    expect(find.text('To sign in to \u2066deploy@two.test\u2069'), findsOneWidget);
    expect(keys.events, ['sign', 'cancelled', 'sign']);
  });

  testWidgets('a vault that locks before the prompt was drawn never starts the key', (tester) async {
    final shell = await start(tester);
    final key = await withKey(shell, const []);
    connector.sign(ConnectionTarget(host: 'web.test', username: 'deploy', privateKey: key.toPem())).ignore();
    await tester.idle();
    shell.vault.lock();
    await shell.settle();
    expect(shell.shows('securityKeyDialog'), isFalse);
    expect(keys.requests, isEmpty);
  });

  testWidgets('locking while the app is in the background stops the wait for a touch at once', (tester) async {
    keys.waitingForTouch = Completer();
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    await shell.tap('host-web');
    shell.vault.lock();
    await tester.idle();
    expect(keys.cancelled, 1, reason: 'no frame is drawn in the background');
    await shell.settle();
  });

  testWidgets('a key that is saved under another dialog closes its own', (tester) async {
    final shell = await start(tester);
    keys.waitingForTouch = Completer();
    await openCreator(shell, 'New');
    await shell.tap('createOnSecurityKey');
    final above = showDialog<bool>(
      context: tester.element(shell.key('securityKeyDialog')),
      builder: (_) => const AlertDialog(title: Text('Trust this server?')),
    );
    await shell.settle();
    keys.waitingForTouch!.complete();
    await shell.until(() => shell.vault.keys.isNotEmpty, 'the key to be saved');
    await shell.settle();
    expect(find.text('Trust this server?'), findsOneWidget);
    expect(shell.shows('createOnSecurityKey'), isFalse);
    above.ignore();
  });

  testWidgets('a device that cannot use security keys does not offer them', (tester) async {
    final shell = await Shell.start(tester, hosts: const []);
    await shell.tap('nav-keys');
    await shell.tap('addKey');
    expect(shell.shows('importKey'), isTrue);
    expect(shell.shows('createOnSecurityKeyChoice'), isFalse);
  });

  testWidgets('a host signs in after a touch, and the prompt names the server', (tester) async {
    keys.waitingForTouch = Completer();
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    await shell.tap('host-web');
    expect(find.text('To sign in to \u2066deploy@web.test\u2069'), findsOneWidget);
    keys.waitingForTouch!.complete();
    await shell.settle();
    expect(connector.signed.single.host, 'web.test');
    expect(shell.shows('securityKeyDialog'), isFalse);
  });

  testWidgets('the wrong security key can be changed for the right one', (tester) async {
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    keys.failures.add(const SecurityKeyException(SecurityKeyFailure.otherKey));
    await shell.tap('host-web');
    expect(find.textContaining('This is not the security key that holds this SSH key.'), findsOneWidget);
    await shell.tap('retrySecurityKey');
    expect(connector.signed, hasLength(1));
  });

  testWidgets('a blocked PIN can only be closed', (tester) async {
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    keys.failures.add(const SecurityKeyException(SecurityKeyFailure.pinBlocked));
    await shell.tap('host-web');
    expect(shell.shows('retrySecurityKey'), isFalse);
    expect(find.text('Close'), findsOneWidget);
    await shell.tap('cancelSecurityKey');
    expect(connector.refused, hasLength(1));
  });

  testWidgets('a cancelled sign-in can be tried again, or done another way', (tester) async {
    keys.waitingForTouch = Completer();
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    await shell.tap('host-web');
    await shell.tap('cancelSecurityKey');
    expect(connector.refused, hasLength(1));
    expect(shell.shows('signInAgain'), isTrue);
    keys.waitingForTouch = null;
    await shell.tap('reconnectNow');
    expect(connector.signed, hasLength(1), reason: 'the saved key is offered again');
  });

  testWidgets('two servers ask one after the other', (tester) async {
    keys.waitingForTouch = Completer();
    final shell = await start(tester);
    final key = await withKey(shell, const []);
    ConnectionTarget to(String name) =>
        ConnectionTarget(host: '$name.test', username: 'deploy', privateKey: key.toPem());
    final both = Future.wait([connector.sign(to('one')), connector.sign(to('two'))]);
    await shell.settle();
    expect(find.text('To sign in to \u2066deploy@one.test\u2069'), findsOneWidget);
    expect(shell.key('securityKeyDialog'), findsOneWidget);
    keys.waitingForTouch!.complete();
    keys.waitingForTouch = Completer();
    await shell.settle();
    expect(find.text('To sign in to \u2066deploy@two.test\u2069'), findsOneWidget);
    keys.waitingForTouch!.complete();
    await shell.settle();
    expect(await both, hasLength(2));
  });

  for (final (what, end) in [
    ('locking the vault', (Shell shell) => shell.lock()),
    (
      'a closed connection',
      (Shell shell) async {
        connector.closed.complete();
        await shell.settle();
      },
    ),
  ]) {
    testWidgets('$what ends the prompt and the wait for a touch', (tester) async {
      keys.waitingForTouch = Completer();
      final shell = await start(tester);
      await withKey(shell, [host('web')]);
      await shell.tap('host-web');
      expect(shell.shows('securityKeyDialog'), isTrue);
      await end(shell);
      expect(shell.shows('securityKeyDialog'), isFalse);
      expect(keys.cancelled, 1);
      expect(connector.refused, hasLength(1));
    });
  }

  testWidgets('a server that asks through the agent waits for Continue', (tester) async {
    keys.pin = testCode();
    final shell = await start(tester);
    final key = await withKey(shell, const [], needsPin: true);
    final target = ConnectionTarget(host: 'web.test', username: 'deploy', privateKey: key.toPem());
    final signature = connector.sign(target, forwarded: true);
    await shell.settle();
    expect(
      find.text(
        '\u2066deploy@web.test\u2069 asks to sign with a key on your security key. '
        'Continue only if you started that.',
      ),
      findsOneWidget,
    );
    expect(keys.requests, isEmpty, reason: 'nothing blinks before the person agreed');
    await tester.enterText(shell.key('securityKeyPin'), keys.pin!);
    await tester.pump();
    await shell.tap('continueSecurityKey');
    expect(await signature, isNotEmpty);

    final refused = connector.sign(target, forwarded: true);
    final expectation = expectLater(refused, throwsA(isA<SignerException>()));
    await shell.settle();
    await shell.tap('cancelSecurityKey');
    await expectation;
    expect(keys.requests, ['sign']);
  });

  testWidgets('Windows asks for the PIN itself', (tester) async {
    keys = FakeSecurityKeys(pin: testCode(), systemAsks: true)..waitingForTouch = Completer();
    final shell = await start(tester);
    await withKey(shell, [host('web')], needsPin: true);
    await shell.tap('host-web');
    expect(shell.shows('securityKeyPin'), isFalse);
    expect(find.text('Follow the Windows prompt.'), findsOneWidget);
  });

  testWidgets('a phone with NFC says how to hold the key, also once NFC is turned on', (tester) async {
    keys
      ..waitingForTouch = Completer()
      ..nfcState = NfcState.off;
    final shell = await start(tester);
    await withKey(shell, [host('web')]);
    await shell.tap('host-web');
    expect(find.textContaining('NFC is off.'), findsOneWidget);
    keys.nfcState = NfcState.on;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await shell.settle();
    expect(find.textContaining('hold it to the back of the phone'), findsOneWidget);
    expect(find.textContaining('NFC is off.'), findsNothing);
  });

  testWidgets('a forwarding rule that starts with the app asks for no touch, and the person can start it', (
    tester,
  ) async {
    const rule = PortForwardEntry(
      id: 'db',
      name: 'db',
      hostId: 'web',
      autoStart: true,
      bindPort: 0,
      destHost: '127.0.0.1',
      destPort: 5432,
    );
    final key = await keys.newKey(SecurityKeyKind.ed25519);
    final shell = await Shell.start(
      tester,
      hosts: [host('web')],
      entries: [KeyEntry(id: 'yubi', name: 'YubiKey', privateKey: key.toPem(), keyType: key.kind.type)],
      rules: const [rule],
      connector: connector,
      securityKeys: keys,
    );
    expect(shell.shows('securityKeyDialog'), isFalse);
    expect(keys.requests, isEmpty);
    await shell.tap('nav-forwards');
    expect(find.textContaining('This sign-in needs your confirmation'), findsOneWidget);
    await shell.tap('forwardSwitch-db');
    expect(connector.signed, hasLength(1));
  });
}

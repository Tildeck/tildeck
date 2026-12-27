import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tildeck/files/sftp_store.dart';
import 'package:tildeck/platform/biometric.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/connection_log.dart';
import 'package:tildeck/ssh/key_install.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/known_hosts.dart';
import 'package:tildeck/ssh/port_forwarding.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/shared_connection.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/ssh/terminal_session.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';

import 'fake_device_keys.dart';
import 'own_vault_support.dart';
import 'test_secrets.dart';

final env = Platform.environment;
final host = env['TILDECK_TEST_SSH_HOST'];
final port = int.tryParse(env['TILDECK_TEST_SSH_PORT'] ?? '') ?? 2222;
final user = env['TILDECK_TEST_SSH_USER'] ?? 'tildeck';
final password = env['TILDECK_TEST_SSH_PASSWORD'];

const dropConnection = r'kill -9 $PPID';

Future<bool> trust({
  required ConnectionTarget target,
  required KnownHost presented,
  required HostKeyStatus status,
  KnownHost? previous,
}) async => true;

class SoftwareSigner implements ExternalSigner {
  SoftwareSigner(String pem, {this.certificate}) : pair = openPrivateKey(pem);

  final OpenSSHKeyPair pair;
  final requests = <SignRequest>[];
  Object? failure;
  Future<void>? confirmed;

  @override
  final String? certificate;

  @override
  String get publicKey => KeyInfo.of(pair).publicKey;

  @override
  Future<Uint8List> sign(SignRequest request) async {
    requests.add(request);
    await confirmed;
    if (failure case final failure?) throw failure;
    return pair.sign(request.data).encode();
  }
}

ConnectionTarget to(List<ExternalSigner> signers, {String? pass, ConnectionTarget? jump}) =>
    ConnectionTarget(host: host!, port: port, username: user, password: pass, signers: signers, jump: jump);

Future<String> run(SSHClient client, String command) async => utf8.decode(await client.run(command)).trim();

Future<void> eventually(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('the condition was not met in time');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final skip = host == null
      ? (env['TILDECK_REQUIRE_SSH_TESTS'] == null ? 'no test SSH server in the environment' : null)
      : null;

  group('a key that signs outside the app', skip: skip, () {
    late VaultCrypto crypto;
    late SshConnector connector;
    late SSHClient admin;

    Future<SSHClient> connect(ConnectionTarget target, {ConnectionLog? log, bool askUser = true, SignPrompt? ask}) =>
        connector.connect(
          target,
          promptHostKey: trust,
          log: log,
          askUser: askUser,
          askToSign: ask ?? signWithoutAsking,
        );

    Future<SoftwareSigner> newSigner(KeyKind kind) async =>
        SoftwareSigner(await generateKey(kind, crypto.sodium, 'external'));

    Future<SoftwareSigner> installed([KeyKind kind = KeyKind.ecdsa256]) async {
      final signer = await newSigner(kind);
      await installKey(admin, signer.publicKey);
      return signer;
    }

    Matcher failsWith(ConnectProblem problem, {bool? repeatable}) => throwsA(
      isA<ConnectException>()
          .having((e) => e.problem, 'problem', problem)
          .having((e) => e.repeatable, 'repeatable', repeatable ?? anything),
    );

    setUpAll(() async {
      if (host == null) fail('TILDECK_REQUIRE_SSH_TESTS is set but no test SSH server was provided.');
      crypto = await VaultCrypto.load();
    });
    setUp(() async {
      connector = SshConnector(knownHosts: MemoryKnownHosts());
      admin = await connect(to(const [], pass: password));
      addTearDown(admin.close);
    });

    for (final kind in [KeyKind.ecdsa256, KeyKind.rsa2048]) {
      test('signs in with ${kind.name}, once, and only after the server took the key', () async {
        final signer = await newSigner(kind);
        await expectLater(connect(to([signer])), failsWith(ConnectProblem.authFailed));
        expect(signer.requests, isEmpty);

        await installKey(admin, signer.publicKey);
        final log = ConnectionLog();
        final client = await connect(to([await newSigner(kind), signer]), log: log);
        addTearDown(client.close);
        expect(await run(client, 'echo in'), 'in');
        expect(signer.requests.single.server, contains(host!));
        expect(log.entries.map((entry) => entry.step), containsAllInOrder([LogStep.tryKey, LogStep.confirmKey]));
        expect(
          log.entries.lastWhere((entry) => entry.step == LogStep.tryKey).detail,
          contains(KeyInfo.of(signer.pair).fingerprint),
        );
      });

      test('signs in with a certificate for ${kind.name}, once', () async {
        final pem = await generateKey(kind, crypto.sodium, 'external');
        final certificate = await run(
          admin,
          "echo '${readKey(pem)!.publicKey}' > /tmp/external.pub && rm -f /tmp/external-cert.pub && "
          'ssh-keygen -q -s /tmp/ca -I tildeck-external -n $user /tmp/external.pub && cat /tmp/external-cert.pub',
        );
        final signer = SoftwareSigner(pem, certificate: certificate);
        final client = await connect(to([signer]));
        addTearDown(client.close);
        expect(await run(client, 'echo in'), 'in');
        expect(signer.requests, hasLength(1));
      });
    }

    for (final (name, newKey) in [('a phone', () async => EcPlatformKey()), ('a computer', RsaPlatformKey.create)]) {
      test('signs in with the key $name keeps in its hardware', () async {
        final dir = await Directory.systemTemp.createTemp('tildeck-hardware-key');
        addTearDown(() => dir.delete(recursive: true));
        final vault = PersonalVault(
          crypto: VaultCrypto.load(),
          resolveFile: () async => File('${dir.path}/vault.json'),
        );
        await vault.load();
        await vault.create(testSecret());
        final chips = FakeChips(newKey: newKey);
        final keys = DeviceKeys.attach(vault, chips, DeviceSettingsStore());
        addTearDown(keys.detach);
        final key = await keys.create('Hardware');
        await installKey(admin, key.publicKey!);
        final signer = keys.signer(key, (server) => BiometricPromptText(title: server, subtitle: '', cancel: ''));
        for (var i = 1; i <= 2; i++) {
          final client = await connect(to([signer]));
          expect(await run(client, 'echo in'), 'in');
          client.close();
          expect(chips.prompts, hasLength(i));
        }
      });
    }

    test('a refused confirmation says so and is not tried again by itself', () async {
      final signer = await installed();
      await expectLater(
        connect(to([signer]), ask: (_) async => null),
        failsWith(ConnectProblem.keyNotConfirmed, repeatable: false),
      );
      signer.failure = const SignerException(ConnectProblem.keyGone);
      await expectLater(connect(to([signer])), failsWith(ConnectProblem.keyGone, repeatable: false));
    });

    test('a person who takes longer than the server may still confirms', () async {
      connector = SshConnector(knownHosts: MemoryKnownHosts(), timeout: const Duration(seconds: 1));
      final signer = await installed();
      signer.confirmed = Future.delayed(const Duration(seconds: 2));
      final client = await connect(to([signer]));
      addTearDown(client.close);
      expect(await run(client, 'echo in'), 'in');
    });

    test('unattended, the key is left alone: a saved password signs in, and nothing else is tried', () async {
      final signer = await installed();
      final client = await connect(to([signer], pass: password), askUser: false);
      client.close();
      await expectLater(
        connect(to([signer]), askUser: false),
        failsWith(ConnectProblem.keyNotConfirmed, repeatable: false),
      );
      expect(signer.requests, isEmpty);
    });

    test('an attempt that only the person can repeat is not repeated by itself', () async {
      final signer = await newSigner(KeyKind.ecdsa256);
      ConnectionTarget nowhere({String? pass}) =>
          ConnectionTarget(host: '127.0.0.1', port: 1, username: user, password: pass, signers: [signer]);
      await expectLater(connect(nowhere()), failsWith(ConnectProblem.unreachable, repeatable: false));
      await expectLater(connect(nowhere(pass: password)), failsWith(ConnectProblem.unreachable, repeatable: true));
    });

    test('two sign-ins ask one after the other', () async {
      final signer = await installed();
      final gate = Completer<void>();
      signer.confirmed = gate.future;
      final both = [
        connect(to([signer])),
        connect(to([signer])),
      ];
      await eventually(() => signer.requests.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(signer.requests, hasLength(1));
      gate.complete();
      for (final client in await Future.wait(both)) {
        client.close();
      }
      expect(signer.requests, hasLength(2));
    });

    test('a jump host and the server behind it each ask', () async {
      final signer = await installed();
      final client = await connect(to([signer], jump: to([signer])));
      addTearDown(client.close);
      expect(await run(client, 'echo in'), 'in');
      expect(signer.requests, hasLength(2));
      expect(droppedConnection(client).repeatable, isFalse);
    });

    test('checking that the server takes the key does not ask', () async {
      final signer = await newSigner(KeyKind.ecdsa256);
      expect(await connector.acceptsKey(to([signer]), promptHostKey: trust), isFalse);
      await installKey(admin, signer.publicKey);
      expect(await connector.acceptsKey(to([signer]), promptHostKey: trust), isTrue);
      expect(signer.requests, isEmpty);
    });

    group('after a drop', () {
      late SoftwareSigner signer;
      setUp(() async => signer = await installed());

      for (final byKey in [true, false]) {
        final (who, what) = byKey ? ('the key', 'waits for the person') : ('a password', 'connects again by itself');
        ConnectionTarget target() => byKey ? to([signer]) : to(const [], pass: password);

        test('a terminal signed in with $who $what', () async {
          final session = TerminalSession(target());
          addTearDown(session.dispose);
          unawaited(session.start(connector, trust));
          await eventually(() => session.state == SessionState.connected);
          session.run(dropConnection);
          await eventually(() => session.state == SessionState.closed);
          expect((session.problem, session.reconnecting), (ConnectProblem.disconnected, !byKey));
          expect(signer.requests, hasLength(byKey ? 1 : 0));
          session.cancelReconnect();
          unawaited(session.reconnect());
          await eventually(() => session.state == SessionState.connected);
          expect(signer.requests, hasLength(byKey ? 2 : 0));
        });

        test('files signed in with $who $what', () async {
          late SSHClient client;
          final store = SftpStore(() async => openSftpOn(client = await connect(target())))..hold();
          addTearDown(store.disconnect);
          await store.connect();
          unawaited(client.run(dropConnection).then<void>((_) {}, onError: (_) {}));
          await eventually(() => !store.connected);
          expect((store.cutOff, store.reconnecting), (true, !byKey));
          store.cancelReconnect();
          await store.connect();
          expect(signer.requests, hasLength(byKey ? 2 : 0));
        });

        test('a forwarding rule signed in with $who $what', () async {
          final manager = ForwardManager();
          addTearDown(manager.dispose);
          const rule = PortForwardEntry(
            id: 'f',
            name: 'f',
            hostId: 'h',
            bindPort: 0,
            destHost: '127.0.0.1',
            destPort: 9,
          );
          final clients = <SSHClient>[];
          await manager.start(
            ownRule(rule, ({required attended}) async {
              final client = await connect(target(), askUser: attended);
              clients.add(client);
              return client;
            }),
          );
          expect(manager.active(rule.id), isNotNull);
          unawaited(clients.single.run(dropConnection).then<void>((_) {}, onError: (_) {}));
          await eventually(() => manager.active(rule.id) == null);
          expect((manager.isOn(rule.id), manager.retryIn(rule.id) != null), (!byKey, !byKey));
          expect(manager.causeOf(rule.id)?.problem, ConnectProblem.disconnected);
        });
      }

      test('a timed attempt of a terminal never asks for the key', () async {
        final session = TerminalSession(to([signer], pass: password));
        addTearDown(session.dispose);
        unawaited(session.start(connector, trust));
        await eventually(() => session.state == SessionState.connected);
        expect(signer.requests, hasLength(1));
        session.reconnection.again();
        await eventually(() => session.state == SessionState.connected);
        expect(signer.requests, hasLength(1));
      });
    });
  });
}

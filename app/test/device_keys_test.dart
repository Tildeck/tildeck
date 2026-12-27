import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:tildeck/platform/biometric.dart';
import 'package:tildeck/platform/device_key_chips.dart';
import 'package:tildeck/settings/device_settings.dart';
import 'package:tildeck/ssh/keys.dart';
import 'package:tildeck/ssh/private_keys.dart';
import 'package:tildeck/ssh/signer.dart';
import 'package:tildeck/ssh/ssh_connector.dart';
import 'package:tildeck/vault/backup.dart';
import 'package:tildeck/vault/device_keys.dart';
import 'package:tildeck/vault/models.dart';
import 'package:tildeck/vault/vault.dart';
import 'package:tildeck/vault/vault_crypto.dart';
import 'package:tildeck/vault/when_unlocked.dart';

import 'fake_device_keys.dart';
import 'test_secrets.dart';

const promptText = BiometricPromptText(title: 'Confirm', subtitle: 'web', cancel: 'Cancel');

List<Uint8List> stringsIn(Uint8List bytes) {
  final parts = <Uint8List>[];
  for (var at = 0; at < bytes.length;) {
    final length = ByteData.sublistView(bytes, at).getUint32(0);
    parts.add(Uint8List.sublistView(bytes, at + 4, at + 4 + length));
    at += 4 + length;
  }
  return parts;
}

BigInt mpint(Uint8List bytes) {
  expect(bytes.first, lessThan(0x80), reason: 'a positive number');
  if (bytes.length > 1 && bytes.first == 0) expect(bytes[1], greaterThanOrEqualTo(0x80), reason: 'no spare zero');
  return bytes.fold(BigInt.zero, (value, byte) => value << 8 | BigInt.from(byte));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final password = testSecret();
  late Directory dir;
  late PersonalVault vault;
  late FakeChips chips;
  late DeviceSettingsStore settings;
  late DeviceKeys keys;

  Future<PersonalVault> openVault(Directory folder) async {
    final opened = PersonalVault(
      crypto: VaultCrypto.load(),
      resolveFile: () async => File('${folder.path}/vault.json'),
    );
    await opened.load();
    return opened;
  }

  DeviceSettingsStore storedSettings() =>
      DeviceSettingsStore(resolveFile: () async => File('${dir.path}/settings.json'));

  Future<void> until(bool Function() done) async {
    while (!done()) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
  }

  Future<void> relock() async {
    vault.lock();
    expect(await vault.unlock(password), isTrue);
    await keys.idle();
  }

  ({Future<Uint8List> signature, Completer<void> closed}) signing(KeyEntry key, Uint8List data) {
    final closed = Completer<void>();
    final signature = keys
        .signer(key, (server) => promptText)
        .sign(SignRequest(server: 'web', data: data, closed: closed.future));
    return (signature: signature, closed: closed);
  }

  Matcher failsWith(ConnectProblem problem) =>
      throwsA(isA<SignerException>().having((e) => e.problem, 'problem', problem));

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('tildeck-device-keys');
    vault = await openVault(dir);
    await vault.create(password);
    chips = FakeChips();
    settings = storedSettings();
    keys = DeviceKeys.attach(vault, chips, settings);
    await keys.idle();
  });
  tearDown(() async {
    keys.detach();
    await keys.idle();
    await dir.delete(recursive: true);
  });

  group('in the form SSH uses', () {
    test('a P-256 key and its signatures, also when a number starts with a high bit', () {
      final data = Uint8List.fromList(testBytes(80));
      for (var i = 0; i < 24; i++) {
        final key = EcPlatformKey();
        final [type, curve, point] = stringsIn(sshKeyBlob(key.subjectPublicKeyInfo));
        expect((ascii.decode(type), ascii.decode(curve)), ('ecdsa-sha2-nistp256', 'nistp256'));
        expect(point, key.point);
        final [name, numbers] = stringsIn(sshSignature('ecdsa-sha2-nistp256', key.sign(data)));
        expect(ascii.decode(name), 'ecdsa-sha2-nistp256');
        final [r, s] = stringsIn(numbers);
        final verifier = pc.ECDSASigner(pc.SHA256Digest())
          ..init(false, pc.PublicKeyParameter<pc.ECPublicKey>(key.publicKey));
        expect(verifier.verifySignature(data, pc.ECSignature(mpint(r), mpint(s))), isTrue);
      }
    });

    test('an RSA key and its signatures', () async {
      final key = await RsaPlatformKey.create();
      final data = Uint8List.fromList(testBytes(80));
      final [type, e, n] = stringsIn(sshKeyBlob(key.subjectPublicKeyInfo));
      expect((ascii.decode(type), mpint(e), mpint(n)), ('ssh-rsa', key.pair.publicExponent, key.pair.modulus));
      final [name, signature] = stringsIn(sshSignature('ssh-rsa', key.sign(data)));
      expect(ascii.decode(name), 'rsa-sha2-256');
      expect(signature, key.sign(data));
    });
  });

  group('the record', () {
    test('holds the public half and the device, and nothing private', () async {
      final key = await keys.create('Phone');
      final saved = vault.keys.single;
      expect(saved.privateKey, isNull);
      expect(saved.publicKey, KeyInfo.ofBlob(blobOf(chips.keys.values.single), 'Phone').publicKey);
      expect(saved.deviceKey!.id, chips.keys.keys.single);
      expect(saved.deviceKey!.id, isNot(key.id));
      final again = VaultEntry.fromJson(key.id, 'key', jsonDecode(jsonEncode(key.dataJson())) as Map<String, dynamic>);
      expect(again.dataJson(), key.dataJson());
      expect(key.dataJson()['private_key'], isNull);
    });

    test('without either half stays an entry this version keeps and does not show', () {
      final data = {'name': 'Odd', 'private_key': null, 'public_key': 'ssh-ed25519 AAAA'};
      expect(VaultEntry.fromJson('k', 'key', data), isA<UnknownEntry>());
      final halfRead = {
        'name': 'Odd',
        'device_key': {'id': 'c', 'device': 'Phone'},
      };
      expect(VaultEntry.fromJson('k', 'key', halfRead), isA<UnknownEntry>());
    });

    test('goes into a backup without anything that could sign', () async {
      final key = await keys.create('Phone');
      expect(exportBackup(vault), isNot(contains(key.deviceKey!.id)));
    });
  });

  group('where the key is', () {
    test('here, on another device, no longer working, or not known now', () async {
      final key = await keys.create('Phone');
      expect(await keys.stateOf(key), DeviceKeyState.here);

      final elsewhere = DeviceKeys.attach(vault, FakeChips(), DeviceSettingsStore());
      addTearDown(elsewhere.detach);
      expect(await elsewhere.stateOf(key), DeviceKeyState.elsewhere);

      chips.answers = false;
      expect(await keys.stateOf(key), DeviceKeyState.unavailable);
      chips.answers = true;
      chips.invalidated.add(key.deviceKey!.id);
      expect(await keys.stateOf(key), DeviceKeyState.lost);
      chips.keys.clear();
      chips.invalidated.clear();
      expect(await keys.stateOf(key), DeviceKeyState.lost, reason: 'this device made it, and it is gone');
    });

    test('a key whose list was lost is known again once it was seen here', () async {
      final key = await keys.create('Phone');
      await settings.update(const DeviceSettings());
      expect(await keys.stateOf(key), DeviceKeyState.here);
      chips.keys.clear();
      expect(await keys.stateOf(key), DeviceKeyState.lost);
    });

    test('the list of keys survives a restart and the settings page', () async {
      final key = await keys.create('Phone');
      final again = storedSettings();
      await again.loaded;
      expect(again.value.deviceKeys, {key.deviceKey!.id: key.id});
      expect(const DeviceSettings().withStateOf(again.value).deviceKeys, again.value.deviceKeys);
    });
  });

  group('creating', () {
    test('leaves nothing behind when the vault cannot be saved', () async {
      chips.whileCreating = () => Directory('${dir.path}/vault.json.$pid.tmp').createSync();
      await expectLater(keys.create('Phone'), throwsA(isA<FileSystemException>()));
      expect([vault.keys, chips.keys, settings.value.deviceKeys], everyElement(isEmpty));
    });

    test('leaves nothing behind when the vault locks meanwhile', () async {
      chips.whileCreating = vault.lock;
      await expectLater(keys.create('Phone'), throwsStateError);
      expect([chips.keys, settings.value.deviceKeys], everyElement(isEmpty));
    });
  });

  group('signing', () {
    final data = Uint8List.fromList(testBytes(40));
    late KeyEntry key;
    setUp(() async => key = await keys.create('Phone'));

    test('asks once and answers with an SSH signature', () async {
      final signature = await signing(key, data).signature;
      expect(ascii.decode(stringsIn(signature).first), 'ecdsa-sha2-nistp256');
      expect(chips.prompts, [promptText]);
    });

    for (final (failure, problem) in [
      (BiometricFailure.cancelled, ConnectProblem.keyNotConfirmed),
      (BiometricFailure.interrupted, ConnectProblem.keyNotConfirmed),
      (BiometricFailure.failed, ConnectProblem.keyNotConfirmed),
      (BiometricFailure.unavailable, ConnectProblem.keyUnavailable),
      (BiometricFailure.invalidated, ConnectProblem.keyGone),
    ]) {
      test('${failure.name} ends as ${problem.name}', () async {
        chips.next = failure;
        await expectLater(signing(key, data).signature, failsWith(problem));
      });
    }

    test('a vault that locks takes the open question away, and unlocking can ask at once', () async {
      chips.waitingForFinger = Completer();
      final signature = expectLater(signing(key, data).signature, failsWith(ConnectProblem.keyNotConfirmed));
      await until(() => chips.prompts.isNotEmpty);
      vault.lock();
      final unlockAsked = biometricPrompts.run(() async => true);
      await signature;
      expect(await unlockAsked.timeout(const Duration(seconds: 5)), isTrue);
    });

    test('a connection that closes takes the open question away', () async {
      chips.waitingForFinger = Completer();
      final (:signature, :closed) = signing(key, data);
      final ended = expectLater(signature, failsWith(ConnectProblem.keyNotConfirmed));
      await until(() => chips.prompts.isNotEmpty);
      closed.complete();
      await ended;
    });

    test('nothing is asked while the vault is locked, or of a connection that closed while it waited', () async {
      vault.lock();
      final (:signature, :closed) = signing(key, data);
      final ended = expectLater(signature, failsWith(ConnectProblem.keyNotConfirmed));
      await pumpEventQueue();
      closed.complete();
      await ended;

      final later = signing(key, data);
      await pumpEventQueue();
      expect(chips.prompts, isEmpty);
      expect(await vault.unlock(password), isTrue);
      await later.signature;
      expect(chips.prompts, hasLength(1));
    });

    test('a signature that comes back after the vault locked is not used', () async {
      final system = _UncancellableChips();
      final here = DeviceKeys.attach(vault, system, DeviceSettingsStore());
      addTearDown(here.detach);
      final stubborn = await here.create('PC');
      system.waitingForFinger = Completer();
      final signature = expectLater(
        here
            .signer(stubborn, (_) => promptText)
            .sign(SignRequest(server: 'web', data: data, closed: Completer<void>().future)),
        failsWith(ConnectProblem.keyNotConfirmed),
      );
      await until(() => system.prompts.isNotEmpty);
      vault.lock();
      system.waitingForFinger!.complete();
      await signature;
    });
  });

  group('destroying', () {
    late KeyEntry key;
    setUp(() async => key = await keys.create('Phone'));

    test('a deleted key is destroyed at the next unlock, and one that was brought back is not', () async {
      await vault.delete(key.id);
      await keys.idle();
      expect(chips.keys, hasLength(1), reason: 'the deletion can still be undone');
      await vault.put(key);
      await relock();
      expect(chips.keys, hasLength(1));
      await vault.delete(key.id);
      await relock();
      expect([chips.keys, settings.value.deviceKeys], everyElement(isEmpty));
    });

    test('a key deleted on another device is destroyed here', () async {
      await vault.applyPushed(accepted: vault.storedRecords.toList(), conflicts: const []);
      final elsewhere = await Directory.systemTemp.createTemp('tildeck-device-keys-other');
      addTearDown(() => elsewhere.delete(recursive: true));
      await File('${dir.path}/vault.json').copy('${elsewhere.path}/vault.json');
      final other = await openVault(elsewhere);
      expect(await other.unlock(password), isTrue);
      await other.delete(key.id);
      await vault.applyPulled(other.storedRecords.where((record) => record.id == key.id), 1);
      expect(vault.keys, isEmpty);
      await relock();
      expect(chips.keys, isEmpty);
    });

    test('a deletion that only the server claims destroys nothing', () async {
      await settings.update(settings.value.copyWith(deviceKeys: {key.deviceKey!.id: 'pulled-as-deleted'}));
      await vault.delete(key.id);
      await vault.applyPulled(const [StoredRecord(id: 'pulled-as-deleted', version: 1, deleted: true)], 1);
      expect(vault.isDeleted('pulled-as-deleted'), isTrue);
      await relock();
      expect(chips.keys, hasLength(1));
    });

    test('a key whose record is only missing is left alone', () async {
      await keys.destroyAll();
      await vault.erase();
      final survivor = await chips.create('survivor');
      expect(survivor, isNotEmpty);
      await settings.update(settings.value.copyWith(deviceKeys: {'survivor': 'record-not-pulled-yet'}));
      await vault.create(password);
      await relock();
      expect(chips.keys.keys, ['survivor']);
    });

    test('nothing is destroyed once the vault locks again, and a failure is tried at the next unlock', () async {
      final second = await keys.create('Second');
      await vault.putAll(const [], deleting: [key.id, second.id]);
      chips.answers = false;
      await relock();
      expect((chips.keys.length, settings.value.deviceKeys.length), (2, 2));
      chips.answers = true;
      vault.lock();
      await keys.idle();
      expect(chips.keys, hasLength(2));
      expect(await vault.unlock(password), isTrue);
      await keys.idle();
      expect(chips.keys, isEmpty);
    });

    test(
      'erasing the vault destroys its keys, also from the locked screen, and a record that returns says so',
      () async {
        expect(await keys.countHere(), 1);
        vault.lock();
        chips.answers = false;
        await expectLater(keys.destroyAll(), throwsA(isA<BiometricException>()));
        expect(await keys.countHere(), 1, reason: 'a key that cannot be asked about still counts');
        chips.answers = true;
        await keys.destroyAll();
        await vault.erase();
        expect((chips.keys.length, await keys.countHere()), (0, 0));
        await vault.create(password);
        await vault.put(key);
        expect(await keys.stateOf(key), DeviceKeyState.lost);
      },
    );
  });

  group('the native side', () {
    const channel = MethodChannel('tildeck/biometric');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('that is missing or fails says so without throwing', () async {
      const chips = ChannelDeviceKeyChips();
      expect((await chips.supported(), await chips.stateOf('a')), (false, ChipKeyState.unavailable));
      messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'failed'));
      expect((await chips.supported(), await chips.stateOf('a')), (false, ChipKeyState.unavailable));
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => {'keySupport': 'available', 'keyState': 'invalidated'}[call.method],
      );
      expect((await chips.supported(), await chips.stateOf('a')), (true, ChipKeyState.invalidated));
    });

    test('never gets a second question while one is open, unlocking included', () async {
      final open = <Completer<Uint8List>>[];
      messenger.setMockMethodCallHandler(channel, (call) {
        if (call.method == 'cancelPrompt') open.last.completeError(PlatformException(code: 'interrupted'));
        if (call.method != 'signWithKey' && call.method != 'obtain') return null;
        open.add(Completer());
        return open.last.future;
      });
      final here = DeviceKeys.attach(vault, const ChannelDeviceKeyChips(), DeviceSettingsStore());
      addTearDown(here.detach);
      final key = KeyEntry(
        id: 'k',
        name: 'Phone',
        deviceKey: const DeviceKey(id: 'c', device: 'Phone'),
        keyType: 'ecdsa-sha2-nistp256',
        fingerprint: 'SHA256:x',
        publicKey: KeyInfo.ofBlob(blobOf(EcPlatformKey()), 'x').publicKey,
      );
      final signature = expectLater(
        here
            .signer(key, (_) => promptText)
            .sign(SignRequest(server: 'web', data: Uint8List(4), closed: Completer<void>().future)),
        failsWith(ConnectProblem.keyNotConfirmed),
      );
      await until(() => open.length == 1);
      vault.lock();
      final unlocking = const ChannelBiometricPlatform().release('v', (
        nonce: Uint8List(12),
        ciphertext: Uint8List(16),
        screenLock: false,
      ), promptText);
      await signature;
      await until(() => open.length == 2);
      open.last.complete(Uint8List(32));
      expect(await unlocking, hasLength(32));
    });
  });

  test('nothing that waited for the end of a request is kept until its connection closes', () async {
    var released = false;
    await vault.whileUnlocked(until: Completer<void>().future, (span) async {
      span.over.then((_) => released = true).ignore();
    });
    await pumpEventQueue();
    expect(released, isTrue);
  });
}

class _UncancellableChips extends FakeChips {
  @override
  Future<void> cancelPrompt() async => throw const BiometricException(BiometricFailure.unavailable);
}

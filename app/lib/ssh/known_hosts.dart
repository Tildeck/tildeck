import 'dart:convert';
import 'dart:io';

import '../vault/models.dart';
import '../vault/vault.dart';
import '../vault/when_unlocked.dart';

/// A host key the user has trusted, identified by host and port.
class KnownHost {
  const KnownHost({required this.type, required this.fingerprint});

  /// The key algorithm, for example `ssh-ed25519`.
  final String type;

  /// OpenSSH-style `SHA256:<base64>` fingerprint of the host key.
  final String fingerprint;
}

/// What the stored keys say about the key a server just presented.
enum HostKeyStatus {
  /// Never connected to this host and port before.
  unknown,

  /// The same key as last time.
  trusted,

  /// A different key than the one trusted before: possibly an attacker in
  /// the middle, possibly a reinstalled server. Never accepted silently.
  changed,
}

typedef HostAddress = (String host, int port, {String? sharedVault});

typedef HostKeyCheck = ({HostKeyStatus status, KnownHost? previous, bool mayTrust});

typedef TrustedKeys = ({KnownHost? key, KnownHost? readersOwn});

abstract class KnownHosts {
  Future<TrustedKeys> trustedAt(HostAddress address);

  Future<void> trust(HostAddress address, KnownHost key);

  bool mayReplaceIn(String? sharedVault) => true;

  void hold(Object owner, Iterable<HostAddress> addresses) {}

  void release(Object owner) {}

  Future<void> trustSilently(HostAddress address, KnownHost key) => trust(address, key);

  Future<KnownHost?> lookup(HostAddress address) async {
    final trusted = await trustedAt(address);
    return trusted.key ?? trusted.readersOwn;
  }

  Future<HostKeyCheck> check(HostAddress address, KnownHost presented) async {
    final (:key, :readersOwn) = await trustedAt(address);
    final known = [?key, ?readersOwn];
    final other = known.where((one) => one.fingerprint != presented.fingerprint).firstOrNull;
    return (
      status: known.isEmpty
          ? HostKeyStatus.unknown
          : other == null
          ? HostKeyStatus.trusted
          : HostKeyStatus.changed,
      previous: other,
      mayTrust: key == null || key.fingerprint == presented.fingerprint || mayReplaceIn(address.sharedVault),
    );
  }

  static String keyFor(String host, int port) => '${host.toLowerCase()}:$port';
}

/// Trusted keys kept in memory only, for tests.
class MemoryKnownHosts extends KnownHosts {
  final _hosts = <String, KnownHost>{};

  @override
  Future<TrustedKeys> trustedAt(HostAddress address) async =>
      (key: _hosts[KnownHosts.keyFor(address.$1, address.$2)], readersOwn: null);

  @override
  Future<void> trust(HostAddress address, KnownHost key) async =>
      _hosts[KnownHosts.keyFor(address.$1, address.$2)] = key;
}

class VaultKnownHosts extends KnownHosts {
  VaultKnownHosts(this.vault) {
    vault.addListener(_keepHeld);
  }

  final PersonalVault vault;
  final _held = <Object, Set<HostAddress>>{};
  final _kept = <HostAddress, TrustedKeys>{};

  @override
  void hold(Object owner, Iterable<HostAddress> addresses) {
    _held[owner] = addresses.map(_lowerCase).toSet();
    _keepHeld();
  }

  @override
  void release(Object owner) {
    _held.remove(owner);
    final needed = {for (final addresses in _held.values) ...addresses};
    _kept.removeWhere((address, _) => !needed.contains(address));
  }

  static HostAddress _lowerCase(HostAddress address) =>
      (address.$1.toLowerCase(), address.$2, sharedVault: address.sharedVault);

  void _keepHeld() {
    if (!vault.isUnlocked) return;
    for (final address in _held.values.expand((addresses) => addresses)) {
      if (vault.vaultWith(address.sharedVault) != null) _kept[address] = _trustedIn(address);
    }
  }

  TrustedKeys _trustedIn(HostAddress address) {
    final entry = _find(address), own = _ofReader(address);
    return (
      key: entry == null ? null : KnownHost(type: entry.keyType, fingerprint: entry.fingerprint),
      readersOwn: own == null ? null : KnownHost(type: own.keyType, fingerprint: own.fingerprint),
    );
  }

  KnownHostEntry? _find(HostAddress address) {
    final key = KnownHosts.keyFor(address.$1, address.$2);
    for (final e in vault.vaultWith(address.sharedVault)?.knownHosts ?? const <KnownHostEntry>[]) {
      if (KnownHosts.keyFor(e.host, e.port) == key) return e;
    }
    return null;
  }

  ReaderKnownHostEntry? _ofReader(HostAddress address) {
    if (address.sharedVault == null) return null;
    final key = KnownHosts.keyFor(address.$1, address.$2);
    return vault.readerKnownHosts
        .where((e) => e.vault == address.sharedVault && KnownHosts.keyFor(e.host, e.port) == key)
        .firstOrNull;
  }

  @override
  Future<TrustedKeys> trustedAt(HostAddress address) async {
    final kept = vault.isUnlocked ? null : _kept[_lowerCase(address)];
    if (kept != null) return kept;
    await vault.whenUnlocked();
    return _trustedIn(address);
  }

  @override
  bool mayReplaceIn(String? sharedVault) => vault.vaultWith(sharedVault)?.takesChanges ?? false;

  @override
  Future<void> trust(HostAddress address, KnownHost key) async {
    final (host, port, :sharedVault) = address;
    final place = vault.vaultWith(sharedVault), own = _ofReader(address), known = _find(address);
    if (place == null) return;
    if (place is SharedVault && !place.takesChanges) {
      if (known == null) {
        await vault.put(
          ReaderKnownHostEntry(
            id: own?.id ?? vault.newId(),
            ownAccount: place.account,
            vault: place.vaultId,
            host: host,
            port: port,
            keyType: key.type,
            fingerprint: key.fingerprint,
          ),
        );
      } else if (known.fingerprint == key.fingerprint && own != null) {
        await vault.putAll(const [], deleting: [own.id]);
      }
      return;
    }
    final trusted = KnownHostEntry(
      id: known?.id ?? vault.newId(),
      host: host,
      port: port,
      keyType: key.type,
      fingerprint: key.fingerprint,
    );
    await place.putAll(
      [trusted],
      deleting: [
        for (final entry in place.knownHosts)
          if (entry.id != trusted.id && KnownHosts.keyFor(entry.host, entry.port) == KnownHosts.keyFor(host, port))
            entry.id,
      ],
    );
    if (own != null) await vault.putAll(const [], deleting: [own.id]);
  }

  @override
  Future<void> trustSilently(HostAddress address, KnownHost key) async {
    if (!vault.isUnlocked) return;
    try {
      await trust(address, key);
    } catch (_) {
      return;
    }
  }

  Future<int> importLegacyFile(File file) async {
    if (!await file.exists()) return 0;
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    var imported = 0;
    for (final MapEntry(:key, :value) in data.entries) {
      final split = key.lastIndexOf(':');
      final port = int.tryParse(key.substring(split + 1));
      final v = value as Map<String, dynamic>;
      if (split < 1 || port == null || await lookup((key.substring(0, split), port, sharedVault: null)) != null) {
        continue;
      }
      await trust((
        key.substring(0, split),
        port,
        sharedVault: null,
      ), KnownHost(type: v['type'] as String, fingerprint: v['fingerprint'] as String));
      imported++;
    }
    await file.delete();
    return imported;
  }
}

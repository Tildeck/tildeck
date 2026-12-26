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

/// The trusted host keys.
abstract class KnownHosts {
  Future<KnownHost?> lookup(String host, int port);

  /// Trust a key for a host, replacing whatever was trusted before.
  Future<void> trust(String host, int port, KnownHost key);

  void hold(Object owner, Iterable<(String, int)> addresses) {}

  void release(Object owner) {}

  Future<void> trustSilently(String host, int port, KnownHost key) => trust(host, port, key);

  Future<HostKeyStatus> check(String host, int port, KnownHost presented) async =>
      statusOf(await lookup(host, port), presented);

  static HostKeyStatus statusOf(KnownHost? known, KnownHost presented) {
    if (known == null) return HostKeyStatus.unknown;
    return known.fingerprint == presented.fingerprint ? HostKeyStatus.trusted : HostKeyStatus.changed;
  }

  static String keyFor(String host, int port) => '${host.toLowerCase()}:$port';
}

/// Trusted keys kept in memory only, for tests.
class MemoryKnownHosts extends KnownHosts {
  final _hosts = <String, KnownHost>{};

  @override
  Future<KnownHost?> lookup(String host, int port) async => _hosts[KnownHosts.keyFor(host, port)];

  @override
  Future<void> trust(String host, int port, KnownHost key) async => _hosts[KnownHosts.keyFor(host, port)] = key;
}

class VaultKnownHosts extends KnownHosts {
  VaultKnownHosts(this.vault) {
    vault.addListener(_keepHeld);
  }

  final Vault vault;
  final _held = <Object, Set<(String, int)>>{};
  final _kept = <String, KnownHost?>{};

  @override
  void hold(Object owner, Iterable<(String, int)> addresses) {
    _held[owner] = addresses.toSet();
    _keepHeld();
  }

  @override
  void release(Object owner) {
    _held.remove(owner);
    final needed = {
      for (final addresses in _held.values)
        for (final (host, port) in addresses) KnownHosts.keyFor(host, port),
    };
    _kept.removeWhere((key, _) => !needed.contains(key));
  }

  void _keepHeld() {
    if (!vault.isUnlocked) return;
    _kept.clear();
    for (final (host, port) in _held.values.expand((addresses) => addresses)) {
      _kept[KnownHosts.keyFor(host, port)] = _trusted(host, port);
    }
  }

  KnownHost? _trusted(String host, int port) => switch (_find(host, port)) {
    null => null,
    final entry => KnownHost(type: entry.keyType, fingerprint: entry.fingerprint),
  };

  KnownHostEntry? _find(String host, int port) {
    final key = KnownHosts.keyFor(host, port);
    for (final e in vault.knownHosts) {
      if (KnownHosts.keyFor(e.host, e.port) == key) return e;
    }
    return null;
  }

  @override
  Future<KnownHost?> lookup(String host, int port) async {
    final key = KnownHosts.keyFor(host, port);
    if (!vault.isUnlocked && _kept.containsKey(key)) return _kept[key];
    await vault.whenUnlocked();
    return _trusted(host, port);
  }

  @override
  Future<void> trust(String host, int port, KnownHost key) => vault.put(
    KnownHostEntry(
      id: _find(host, port)?.id ?? vault.newId(),
      host: host,
      port: port,
      keyType: key.type,
      fingerprint: key.fingerprint,
    ),
  );

  @override
  Future<void> trustSilently(String host, int port, KnownHost key) async {
    if (!vault.isUnlocked) return;
    try {
      await trust(host, port, key);
    } catch (_) {
      return;
    }
  }

  /// Moves keys trusted before the vault existed (a plain JSON file of public
  /// fingerprints) into the vault, then removes the file.
  Future<int> importLegacyFile(File file) async {
    if (!await file.exists()) return 0;
    final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
    var imported = 0;
    for (final MapEntry(:key, :value) in data.entries) {
      final split = key.lastIndexOf(':');
      final port = int.tryParse(key.substring(split + 1));
      final v = value as Map<String, dynamic>;
      if (split < 1 || port == null || await lookup(key.substring(0, split), port) != null) continue;
      await trust(
        key.substring(0, split),
        port,
        KnownHost(type: v['type'] as String, fingerprint: v['fingerprint'] as String),
      );
      imported++;
    }
    await file.delete();
    return imported;
  }
}

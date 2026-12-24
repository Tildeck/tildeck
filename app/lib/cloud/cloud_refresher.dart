import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../vault/models.dart';
import '../vault/vault.dart';
import 'aws.dart';
import 'azure.dart';
import 'cloud_client.dart';
import 'cloud_machine.dart';
import 'cloud_merge.dart';
import 'token_clouds.dart';

class CloudRefresher extends ChangeNotifier {
  CloudRefresher(this.vault, {CloudClient Function()? connect, DateTime Function()? clock})
    : _connect = connect ?? (() => CloudClient(http.Client())),
      _now = clock ?? DateTime.now {
    vault.addListener(_stopWhenLocked);
  }

  static final _ofVault = Expando<CloudRefresher>();

  static CloudRefresher of(Vault vault) => _ofVault[vault] ??= CloudRefresher(vault);

  @visibleForTesting
  static void use(CloudRefresher refresher) => _ofVault[refresher.vault] = refresher;

  final Vault vault;
  final CloudClient Function() _connect;
  final DateTime Function() _now;
  final _running = <String, CloudClient>{};
  bool _startedOnce = false;

  static const _recently = Duration(minutes: 5);

  bool isRunning(String linkId) => _running.containsKey(linkId);

  void cancel(String linkId) => _running[linkId]?.cancel();

  void _stopWhenLocked() {
    if (vault.status == VaultStatus.unlocked) return;
    for (final client in _running.values.toList()) {
      client.cancel();
    }
  }

  void refreshOnStart() {
    if (_startedOnce) return;
    _startedOnce = true;
    for (final link in vault.cloudLinks) {
      final last = link.refreshedAt;
      final isRecent = last != null && _now().difference(last).abs() < _recently;
      if (link.refreshOnStart && !isRecent) refresh(link).ignore();
    }
  }

  Future<CloudListing> list(CloudLinkEntry link) async {
    if (isRunning(link.id)) throw StateError('already refreshing');
    final client = _running[link.id] = _connect();
    notifyListeners();
    try {
      return await switch (link.provider) {
        CloudProvider.aws => listAws(client, link),
        CloudProvider.digitalOcean => listDigitalOcean(client, link),
        CloudProvider.azure => listAzure(client, link),
        CloudProvider.hetzner => listHetzner(client, link),
      };
    } on TypeError {
      return const CloudListing(problems: [CloudProblem(CloudProblemKind.unexpected)]);
    } finally {
      client.close();
      _running.remove(link.id);
      notifyListeners();
    }
  }

  Future<CloudResult?> refresh(CloudLinkEntry link, {bool bringBackDeleted = false}) async {
    if (isRunning(link.id)) return null;
    try {
      return await apply(link.id, await list(link), bringBackDeleted: bringBackDeleted);
    } on CloudCancelled {
      return null;
    }
  }

  Future<CloudResult?> apply(String linkId, CloudListing listing, {bool bringBackDeleted = false}) async {
    if (vault.status != VaultStatus.unlocked) return null;
    final link = vault.entry<CloudLinkEntry>(linkId);
    if (link == null) return null;
    final merge = mergeMachines(vault, link, listing, bringBackDeleted: bringBackDeleted, now: _now());
    if (merge == null) return null;
    await vault.putAll([...merge.hosts, link.refreshed(_now(), merge.result)]);
    return merge.result;
  }

  @override
  void dispose() {
    vault.removeListener(_stopWhenLocked);
    super.dispose();
  }
}

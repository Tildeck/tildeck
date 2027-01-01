import 'dart:async';

import 'package:clock/clock.dart' as time;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../vault/models.dart';
import '../vault/vault.dart';
import 'aws.dart';
import 'azure.dart';
import 'cloud_client.dart';
import 'cloud_machine.dart';
import 'cloud_merge.dart';
import 'host_ids.dart';
import 'token_clouds.dart';

class CloudRefresher extends ChangeNotifier {
  CloudRefresher(this.vault, {CloudClient Function()? connect, DateTime Function()? clock})
    : _connect = connect ?? (() => CloudClient(http.Client())),
      _now = clock ?? time.clock.now {
    _wasOpen = _isOpen;
    vault.addListener(_onVault);
  }

  static final _ofVault = Expando<CloudRefresher>();

  static CloudRefresher of(Vault vault) => _ofVault[vault] ??= CloudRefresher(vault);

  @visibleForTesting
  static void use(CloudRefresher refresher) => _ofVault[refresher.vault] = refresher;

  final Vault vault;
  final CloudClient Function() _connect;
  final DateTime Function() _now;
  final _running = <String, CloudClient>{};
  final _triedByItself = <String, DateTime>{};
  late bool _wasOpen;

  static const _fresh = Duration(minutes: 30);
  static const _longestPull = Duration(seconds: 10);

  bool isRunning(String linkId) => _running.containsKey(linkId);

  void cancel(String linkId) => _running[linkId]?.cancel();

  bool get _isOpen => vault.status == VaultStatus.unlocked && vault.takesChanges;

  void _onVault() {
    final wasOpen = _wasOpen;
    _wasOpen = _isOpen;
    if (!wasOpen || _isOpen) return;
    _triedByItself.clear();
    for (final client in _running.values.toList()) {
      client.cancel();
    }
  }

  bool get hasDue => _isOpen && vault.cloudLinks.any(_isDue);

  bool _isDue(CloudLinkEntry link) {
    bool isRecent(DateTime? at) => at != null && _now().difference(at).abs() < _fresh;
    return link.refreshOnStart &&
        vault.entry<GroupEntry>(link.groupId) != null &&
        !isRunning(link.id) &&
        !isRecent(vault.lastCloudRefresh(link.id)?.at) &&
        !isRecent(_triedByItself[link.id]);
  }

  Future<void> refreshDue({required bool Function() isInOrder}) async {
    if (!_isOpen || !isInOrder()) return;
    final due = [...vault.cloudLinks.where(_isDue)];
    for (final link in due) {
      _triedByItself[link.id] = _now();
    }
    bool isStillWanted(String linkId) => isInOrder() && (vault.entry<CloudLinkEntry>(linkId)?.refreshOnStart ?? false);
    await Future.wait([for (final link in due) _refresh(link.id, mayGoOn: () => isStillWanted(link.id))]);
  }

  Future<void> _pull() async => await vault.personal.refreshNow?.call();

  Future<T> _whileRunning<T>(String linkId, Future<T> Function(CloudClient client) work) async {
    if (isRunning(linkId)) throw StateError('already refreshing');
    final client = _running[linkId] = _connect();
    notifyListeners();
    try {
      return await work(client);
    } finally {
      client.close();
      _running.remove(linkId);
      notifyListeners();
    }
  }

  Future<CloudListing> list(CloudLinkEntry link) => _whileRunning(link.id, (client) => _list(client, link));

  Future<CloudListing> _list(CloudClient client, CloudLinkEntry link) async {
    try {
      return await switch (link.provider) {
        CloudProvider.aws => listAws(client, link),
        CloudProvider.digitalOcean => listDigitalOcean(client, link),
        CloudProvider.azure => listAzure(client, link),
        CloudProvider.hetzner => listHetzner(client, link),
      };
    } on TypeError {
      return const CloudListing(problems: [CloudProblem(CloudProblemKind.unexpected)]);
    }
  }

  Future<CloudResult?> refresh(CloudLinkEntry link, {bool bringBackDeleted = false}) => _refresh(
    link.id,
    bringBackDeleted: bringBackDeleted,
    after: () => _pull().timeout(_longestPull, onTimeout: () {}),
  );

  static bool _always() => true;

  Future<CloudResult?> _refresh(
    String linkId, {
    bool bringBackDeleted = false,
    Future<void> Function()? after,
    bool Function() mayGoOn = _always,
  }) async {
    if (!_isOpen || isRunning(linkId)) return null;
    try {
      final read = await _whileRunning(linkId, (client) async {
        if (after != null) await client.untilCancelled(after());
        return _listLatest(client, linkId, mayGoOn);
      });
      return read == null || !mayGoOn()
          ? null
          : await apply(read.link, read.listing, bringBackDeleted: bringBackDeleted);
    } on CloudCancelled {
      return null;
    }
  }

  Future<({CloudLinkEntry link, CloudListing listing})?> _listLatest(
    CloudClient client,
    String linkId,
    bool Function() mayGoOn,
  ) async {
    while (true) {
      final link = vault.entry<CloudLinkEntry>(linkId);
      if (link == null || !mayGoOn()) return null;
      final listing = await _list(client, link);
      if (_latestReadingLike(link) != null) return (link: link, listing: listing);
    }
  }

  CloudLinkEntry? _latestReadingLike(CloudLinkEntry read) => switch (vault.entry<CloudLinkEntry>(read.id)) {
    final latest? when latest.readsTheSameAs(read) => latest,
    _ => null,
  };

  Future<CloudResult?> apply(CloudLinkEntry read, CloudListing listing, {bool bringBackDeleted = false}) async {
    if (!_isOpen) return null;
    final link = _latestReadingLike(read);
    if (link == null) return null;
    final merge = mergeMachines(vault, link, listing, bringBackDeleted: bringBackDeleted, now: _now());
    if (merge == null) return null;
    final id = vault.lastCloudRefresh(link.id)?.id ?? hostIdFor(link.hostIdSeed, 'last refresh');
    final refresh = CloudRefreshEntry(id: id, linkId: link.id, at: _now(), result: merge.result);
    await vault.putAll([refresh], refreshed: merge.hosts);
    return merge.result;
  }

  @override
  void dispose() {
    vault.removeListener(_onVault);
    super.dispose();
  }
}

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
      _now = clock ?? time.clock.now,
      _open = vault.status == VaultStatus.unlocked {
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
  Future<bool> Function()? pullFirst;
  final _triedByItself = <String, DateTime>{};
  Timer? _timer;
  bool _open;

  static const _fresh = Duration(minutes: 30);
  static const _checksEvery = Duration(minutes: 5);
  static const _longestPull = Duration(seconds: 10);

  bool isRunning(String linkId) => _running.containsKey(linkId);

  void cancel(String linkId) => _running[linkId]?.cancel();

  void _onVault() {
    final wasOpen = _open;
    _open = vault.status == VaultStatus.unlocked;
    if (_open == wasOpen) return;
    if (_open) {
      if (_timer != null) refreshDue().ignore();
      return;
    }
    _triedByItself.clear();
    for (final client in _running.values.toList()) {
      client.cancel();
    }
  }

  void start() {
    _timer ??= Timer.periodic(_checksEvery, (_) => refreshDue().ignore());
    refreshDue().ignore();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  bool _isDue(CloudLinkEntry link) {
    bool isRecent(DateTime? at) => at != null && _now().difference(at).abs() < _fresh;
    return link.refreshOnStart &&
        !isRunning(link.id) &&
        !isRecent(vault.lastCloudRefresh(link.id)?.at) &&
        !isRecent(_triedByItself[link.id]);
  }

  Future<void> refreshDue() async {
    if (!_open || !vault.cloudLinks.any(_isDue) || !await _pull() || !_open) return;
    final due = [...vault.cloudLinks.where(_isDue)];
    for (final link in due) {
      _triedByItself[link.id] = _now();
    }
    await Future.wait([for (final link in due) _refresh(link.id)]);
  }

  Future<bool> _pull() async => await pullFirst?.call() ?? true;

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
    after: () => _pull().timeout(_longestPull, onTimeout: () => false),
  );

  Future<CloudResult?> _refresh(String linkId, {bool bringBackDeleted = false, Future<bool> Function()? after}) async {
    if (isRunning(linkId)) return null;
    try {
      final read = await _whileRunning(linkId, (client) async {
        if (after != null) await client.untilCancelled(after());
        return _listLatest(client, linkId);
      });
      return read == null ? null : await apply(read.link, read.listing, bringBackDeleted: bringBackDeleted);
    } on CloudCancelled {
      return null;
    }
  }

  Future<({CloudLinkEntry link, CloudListing listing})?> _listLatest(CloudClient client, String linkId) async {
    while (true) {
      final link = vault.entry<CloudLinkEntry>(linkId);
      if (link == null) return null;
      final listing = await _list(client, link);
      if (_latestReadingLike(link) != null) return (link: link, listing: listing);
    }
  }

  CloudLinkEntry? _latestReadingLike(CloudLinkEntry read) => switch (vault.entry<CloudLinkEntry>(read.id)) {
    final latest? when latest.readsTheSameAs(read) => latest,
    _ => null,
  };

  Future<CloudResult?> apply(CloudLinkEntry read, CloudListing listing, {bool bringBackDeleted = false}) async {
    if (vault.status != VaultStatus.unlocked) return null;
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
    stop();
    vault.removeListener(_onVault);
    super.dispose();
  }
}

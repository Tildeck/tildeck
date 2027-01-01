part of 'models.dart';

enum CloudProvider {
  aws('AWS'),
  digitalOcean('DigitalOcean'),
  azure('Microsoft Azure'),
  hetzner('Hetzner Cloud');

  const CloudProvider(this.title);

  final String title;
}

enum AwsService {
  ec2('EC2'),
  lightsail('Lightsail');

  const AwsService(this.title);

  final String title;
}

enum CloudAddress { publicIp, privateIp, ipv6, dnsName }

enum CloudTagSource { labels, region, size }

enum CloudSubgroups { none, region, tag }

enum CloudProblemKind {
  wrongKey,
  noPermission,
  limit,
  regionOff,
  expired,
  noConnection,
  slow,
  imagesUnread,
  unexpected,
}

class CloudProblem {
  const CloudProblem(this.kind, {this.scope = '', this.code = ''});

  final CloudProblemKind kind;
  final String scope;
  final String code;

  Map<String, Object?> toJson() => {'kind': kind.name, 'scope': scope, 'code': code};

  static CloudProblem fromJson(Map<String, dynamic> d) => CloudProblem(
    CloudProblemKind.values.asNameMap()[d['kind']] ?? CloudProblemKind.unexpected,
    scope: d['scope'] as String? ?? '',
    code: d['code'] as String? ?? '',
  );
}

class CloudResult {
  const CloudResult({
    this.added = 0,
    this.updated = 0,
    this.deletedByUser = 0,
    this.withoutAddress = 0,
    this.problems = const [],
  });

  final int added;
  final int updated;
  final int deletedByUser;
  final int withoutAddress;
  final List<CloudProblem> problems;

  Map<String, Object?> toJson() => {
    'added': added,
    'updated': updated,
    'deleted_by_user': deletedByUser,
    'without_address': withoutAddress,
    'problems': [for (final p in problems) p.toJson()],
  };

  static CloudResult fromJson(Map<String, dynamic> d) => CloudResult(
    added: d['added'] as int? ?? 0,
    updated: d['updated'] as int? ?? 0,
    deletedByUser: d['deleted_by_user'] as int? ?? 0,
    withoutAddress: d['without_address'] as int? ?? 0,
    problems: [
      for (final p in d['problems'] as List? ?? const []) CloudProblem.fromJson((p as Map).cast<String, dynamic>()),
    ],
  );
}

class CloudLinkEntry extends VaultEntry {
  const CloudLinkEntry({
    required super.id,
    required this.provider,
    required this.groupId,
    required this.hostIdSeed,
    this.formerSeeds = const [],
    this.credentials = const {},
    this.regions = const [],
    this.services = const {AwsService.ec2},
    this.address = CloudAddress.publicIp,
    this.tags = const {CloudTagSource.labels},
    this.subgroups = CloudSubgroups.none,
    this.subgroupTag = '',
    this.userFromGroup = false,
    this.onlyTagged = '',
    this.withStopped = true,
    this.refreshOnStart = false,
  });

  static const recordType = 'cloud_link';

  final CloudProvider provider;
  final String groupId;
  final String hostIdSeed;
  final List<String> formerSeeds;
  final Map<String, String> credentials;
  final List<String> regions;
  final Set<AwsService> services;
  final CloudAddress address;
  final Set<CloudTagSource> tags;
  final CloudSubgroups subgroups;
  final String subgroupTag;
  final bool userFromGroup;
  final String onlyTagged;
  final bool withStopped;
  final bool refreshOnStart;

  List<String> get seeds => [hostIdSeed, ...formerSeeds];

  CloudLinkEntry movedTo({required String linkId, required String idSeed, required String groupId}) =>
      fromJson(linkId, {...dataJson(), 'group_id': groupId, 'host_id_seed': idSeed, 'former_seeds': const []})!;

  bool readsTheSameAs(CloudLinkEntry other) =>
      provider == other.provider &&
      mapEquals(credentials, other.credentials) &&
      listEquals(regions, other.regions) &&
      setEquals(services, other.services) &&
      userFromGroup == other.userFromGroup;

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {
    'provider': provider.name,
    'group_id': groupId,
    'host_id_seed': hostIdSeed,
    'former_seeds': formerSeeds,
    'credentials': credentials,
    'regions': regions,
    'services': [for (final s in services) s.name],
    'address': address.name,
    'tags': [for (final s in tags) s.name],
    'subgroups': subgroups.name,
    'subgroup_tag': subgroupTag,
    'user_from_group': userFromGroup,
    'only_tagged': onlyTagged,
    'with_stopped': withStopped,
    'refresh_on_start': refreshOnStart,
  };

  static CloudLinkEntry? fromJson(String id, Map<String, dynamic> d) {
    final provider = CloudProvider.values.asNameMap()[d['provider']];
    if (provider == null) return null;
    Set<T> named<T extends Enum>(List<T> values, String field) => {
      for (final name in d[field] as List? ?? const []) ?values.asNameMap()[name],
    };
    return CloudLinkEntry(
      id: id,
      provider: provider,
      groupId: d['group_id'] as String? ?? '',
      hostIdSeed: d['host_id_seed'] as String? ?? id,
      formerSeeds: [...?(d['former_seeds'] as List?)?.cast<String>()],
      credentials: {...?(d['credentials'] as Map?)?.cast<String, String>()},
      regions: [...?(d['regions'] as List?)?.cast<String>()],
      services: named(AwsService.values, 'services'),
      address: CloudAddress.values.asNameMap()[d['address']] ?? CloudAddress.publicIp,
      tags: named(CloudTagSource.values, 'tags'),
      subgroups: CloudSubgroups.values.asNameMap()[d['subgroups']] ?? CloudSubgroups.none,
      subgroupTag: d['subgroup_tag'] as String? ?? '',
      userFromGroup: d['user_from_group'] as bool? ?? false,
      onlyTagged: d['only_tagged'] as String? ?? '',
      withStopped: d['with_stopped'] as bool? ?? true,
      refreshOnStart: d['refresh_on_start'] as bool? ?? false,
    );
  }
}

class CloudRefreshEntry extends VaultEntry {
  const CloudRefreshEntry({required super.id, required this.linkId, required this.at, required this.result});

  static const recordType = 'cloud_refresh';

  final String linkId;
  final DateTime at;
  final CloudResult result;

  static String idFor(String hostIdSeed) => hostIdFor(hostIdSeed, 'last refresh');

  CloudRefreshEntry movedTo({required String linkId, required String idSeed}) =>
      CloudRefreshEntry(id: idFor(idSeed), linkId: linkId, at: at, result: result);

  @override
  String get type => recordType;

  @override
  Map<String, Object?> dataJson() => {'link_id': linkId, 'at': at.toUtc().toIso8601String(), 'result': result.toJson()};

  static CloudRefreshEntry? fromJson(String id, Map<String, dynamic> d) {
    final at = DateTime.tryParse(d['at'] as String? ?? '');
    if (at == null) return null;
    return CloudRefreshEntry(
      id: id,
      linkId: d['link_id'] as String? ?? '',
      at: at,
      result: CloudResult.fromJson((d['result'] as Map? ?? const {}).cast<String, dynamic>()),
    );
  }
}

enum CloudAbsence { gone, leftOut }

class CloudOrigin {
  const CloudOrigin({
    required this.linkId,
    required this.provider,
    required this.machine,
    this.idSeed = '',
    this.scope = '',
    required this.name,
    required this.address,
    this.username = '',
    this.tags = const [],
    this.ownTags = const [],
    this.subgroup = '',
    this.absence,
  });

  final String linkId;
  final CloudProvider provider;
  final String machine;
  final String idSeed;
  final String scope;
  final String name;
  final String address;
  final String username;
  final List<String> tags;
  final List<String> ownTags;
  final String subgroup;
  final CloudAbsence? absence;

  CloudOrigin withAbsence(CloudAbsence? absence) => fromJson({...toJson(), 'absence': absence?.name})!;

  CloudOrigin movedTo({required String linkId, required String idSeed}) =>
      fromJson({...toJson(), 'link_id': linkId, 'id_seed': idSeed})!;

  CloudOrigin withOwnTags(List<String> ownTags) => fromJson({...toJson(), 'own_tags': ownTags})!;

  Map<String, Object?> toJson() => {
    'link_id': linkId,
    'provider': provider.name,
    'machine': machine,
    'id_seed': idSeed,
    'scope': scope,
    'name': name,
    'address': address,
    'username': username,
    'tags': tags,
    'own_tags': ownTags,
    'subgroup': subgroup,
    'absence': absence?.name,
  };

  static CloudOrigin? fromJson(Map<String, dynamic>? d) {
    final provider = CloudProvider.values.asNameMap()[d?['provider']];
    if (d == null || provider == null) return null;
    return CloudOrigin(
      linkId: d['link_id'] as String,
      provider: provider,
      machine: d['machine'] as String,
      idSeed: d['id_seed'] as String? ?? '',
      scope: d['scope'] as String? ?? '',
      name: d['name'] as String? ?? '',
      address: d['address'] as String? ?? '',
      username: d['username'] as String? ?? '',
      tags: [...?(d['tags'] as List?)?.cast<String>()],
      ownTags: [...?(d['own_tags'] as List?)?.cast<String>()],
      subgroup: d['subgroup'] as String? ?? '',
      absence: CloudAbsence.values.asNameMap()[d['absence']],
    );
  }
}

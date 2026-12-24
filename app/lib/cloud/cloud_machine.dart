import '../ssh/host_os.dart';
import '../vault/models.dart';

typedef CloudLabel = ({String key, String value});

class CloudMachine {
  const CloudMachine({
    required this.id,
    required this.name,
    this.scope = '',
    this.region = '',
    this.size = '',
    this.running = true,
    this.addresses = const {},
    this.labels = const [],
    this.username = '',
    this.os,
  });

  final String id;
  final String name;
  final String scope;
  final String region;
  final String size;
  final bool running;
  final Map<CloudAddress, String> addresses;
  final List<CloudLabel> labels;
  final String username;
  final HostOs? os;
}

class CloudListing {
  const CloudListing({this.machines = const [], this.read = const {}, this.problems = const []});

  final List<CloudMachine> machines;
  final Set<String> read;
  final List<CloudProblem> problems;
}

class CloudFailure implements Exception {
  const CloudFailure(this.kind, {this.code = ''});

  final CloudProblemKind kind;
  final String code;

  CloudProblem at(String scope) => CloudProblem(kind, scope: scope, code: code);
}

class CloudCancelled implements Exception {
  const CloudCancelled();
}

CloudLabel labelOf(String tag) {
  final at = tag.indexOf(':');
  return at <= 0 ? (key: tag, value: '') : (key: tag.substring(0, at), value: tag.substring(at + 1));
}

List<CloudLabel> labelsOf(Map<Object?, Object?>? tags) => [
  for (final MapEntry(:key, :value) in (tags ?? const {}).entries) (key: '$key', value: '${value ?? ''}'),
];

Map<CloudAddress, String> addressesOf(Map<CloudAddress, Object?> found) => {
  for (final MapEntry(:key, :value) in found.entries)
    if (value is String && value.isNotEmpty) key: value,
};

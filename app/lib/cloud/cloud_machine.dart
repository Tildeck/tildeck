import '../ssh/host_os.dart';
import '../vault/models.dart';
import '../vault/outside_text.dart';

typedef CloudLabel = ({String key, String value});

class CloudMachine {
  CloudMachine({
    required this.id,
    required String name,
    this.scope = '',
    String region = '',
    String size = '',
    this.running = true,
    Map<CloudAddress, String> addresses = const {},
    List<CloudLabel> labels = const [],
    String? username,
    this.os,
  }) : name = _firstFilled(withoutControls(name), id),
       region = withoutControls(region),
       size = withoutControls(size),
       addresses = addresses.map((kind, address) => MapEntry(kind, withoutControls(address))),
       labels = [
         for (final (:key, :value) in labels)
           if (withoutControls(key) case final key when key.isNotEmpty) (key: key, value: withoutControls(value)),
       ],
       username = username == null ? null : withoutControls(username);

  static String _firstFilled(String name, String id) => name.isEmpty ? id : name;

  final String id;
  final String name;
  final String scope;
  final String region;
  final String size;
  final bool running;
  final Map<CloudAddress, String> addresses;
  final List<CloudLabel> labels;
  final String? username;
  final HostOs? os;
}

class CloudListing {
  const CloudListing({this.machines = const [], this.read = const {}, this.problems = const []});

  final List<CloudMachine> machines;
  final Set<String> read;
  final List<CloudProblem> problems;

  bool get isWhole => read.isNotEmpty && problems.every((problem) => read.contains(problem.scope));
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

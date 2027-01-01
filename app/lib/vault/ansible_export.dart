import 'host_folders.dart';
import 'host_settings.dart';
import 'models.dart';
import 'vault.dart';

String hostsToAnsibleInventory(Vault vault) {
  final hosts = [
    for (final host in vault.hosts)
      if (host.isSsh) host,
  ];
  final hostNames = <String>{};
  final names = {for (final host in hosts) host.id: _unique(_word(host.name, or: host.host), hostNames)};
  final paths = folderOrder([for (final host in hosts) canonicalGroup(host.group)]).where((p) => p.isNotEmpty).toList();
  final groupNames = <String>{};
  final groups = {for (final path in paths) path: _unique(_groupName(leafOf(path)), groupNames)};
  final tags = {for (final host in hosts) ...host.tags}.toList()..sort();
  final tagGroups = {for (final tag in tags) tag: _unique(_groupName(tag), groupNames)};
  List<String> members(bool Function(HostEntry host) belongs) => [
    for (final host in hosts)
      if (belongs(host)) names[host.id]!,
  ];
  final sections = <String, List<String>>{
    for (final path in paths) ...{
      groups[path]!: members((host) => canonicalGroup(host.group) == path),
      '${groups[path]}:children': [
        for (final child in paths)
          if (child != path && ancestorsOf(child).lastOrNull == path) groups[child]!,
      ],
    },
    for (final tag in tags) tagGroups[tag]!: members((host) => host.tags.contains(tag)),
  };
  return [
    for (final host in hosts) _line(vault, host, names[host.id]!),
    for (final MapEntry(key: section, value: lines) in sections.entries)
      if (lines.isNotEmpty) ...['', '[$section]', ...lines],
    '',
  ].join('\n');
}

String _line(Vault vault, HostEntry host, String name) {
  final address = withAddressInTheVault(vault, host);
  final jumps = [for (final hop in jumpChainOf(vault, host).reversed) _jump(withAddressInTheVault(vault, hop))];
  return [
    name,
    'ansible_host=${_value(host.host)}',
    if (address.port != 22) 'ansible_port=${address.port}',
    if (address.username.isNotEmpty) 'ansible_user=${_value(address.username)}',
    if (jumps.isNotEmpty) 'ansible_ssh_common_args=${_value('-o ProxyJump=${_value(jumps.join(','))}')}',
  ].join(' ');
}

String _jump(HostEntry hop) {
  final host = hop.host.contains(':') ? '[${hop.host}]' : hop.host;
  return '${hop.username.isEmpty ? '' : '${hop.username}@'}$host${hop.port == 22 ? '' : ':${hop.port}'}';
}

String _unique(String name, Set<String> taken) {
  var unique = name;
  for (var n = 2; !taken.add(unique); n++) {
    unique = '${name}_$n';
  }
  return unique;
}

String _word(String name, {required String or}) {
  final word = name.trim().replaceAll(RegExp(r'''[\s\[\]:,#;="'\\]+'''), '-').replaceAll(RegExp(r'^-+|-+$'), '');
  return word.isEmpty ? or : word;
}

String _groupName(String name) {
  final word = name.replaceAll(RegExp(r'[^\p{L}\p{N}_]+', unicode: true), '_');
  return RegExp(r'^\d').hasMatch(word) ? '_$word' : word;
}

String _value(String text) =>
    text.contains(RegExp(r'''[\s#"'\\]''')) ? "'${text.replaceAll("'", _quoteInQuotes)}'" : text;

const _quoteInQuotes = '\'"\'"\'';

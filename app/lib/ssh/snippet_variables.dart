const _name = '[A-Za-z0-9_-][A-Za-z0-9_.-]*';

final _variable = RegExp('\\{\\{\\s*($_name)\\s*\\}\\}');
final _keptAsWritten = RegExp('\\{\\{!(\\s*$_name\\s*)\\}\\}');

final _goBlock = RegExp(r'\{\{-?\s*(?:if|range|with|define|block)\s');
const _goWords = {'end', 'else', 'break', 'continue'};

bool Function(String name) _isVariableIn(String command) {
  final hasGoBlock = _goBlock.hasMatch(command);
  return (name) => !hasGoBlock || !_goWords.contains(name);
}

List<String> variablesIn(String command) {
  final isVariable = _isVariableIn(command);
  return {
    for (final match in _variable.allMatches(command))
      if (isVariable(match[1]!)) match[1]!,
  }.toList();
}

String fillVariables(String command, Map<String, String> values) {
  final isVariable = _isVariableIn(command);
  return command.splitMapJoin(
    _variable,
    onMatch: (match) => isVariable(match[1]!) ? values[match[1]!] ?? match[0]! : match[0]!,
    onNonMatch: (text) => text.replaceAllMapped(_keptAsWritten, (kept) => '{{${kept[1]}}}'),
  );
}

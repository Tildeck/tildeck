String droppedPathsInput(List<String> paths) => '${[for (final p in paths) p.contains(' ') ? '"$p"' : p].join(' ')} ';

import 'package:flutter/material.dart' show Brightness, TextStyle;
import 'package:re_highlight/languages/accesslog.dart';
import 'package:re_highlight/languages/apache.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/dos.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/nginx.dart';
import 'package:re_highlight/languages/perl.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/properties.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart' show Mode;
import 'package:re_highlight/styles/github-dark.dart';
import 'package:re_highlight/styles/github.dart';

import 'entry.dart';

(String, Mode)? languageOf(String path) {
  final name = path.substring(path.lastIndexOf('/') + 1).toLowerCase();
  if (name.startsWith('dockerfile') || name == 'containerfile') return ('dockerfile', langDockerfile);
  if (name == 'makefile' || name == 'gnumakefile') return ('makefile', langMakefile);
  if (name == '.htaccess' || path.contains('/apache2/') || path.contains('/httpd/')) return ('apache', langApache);
  if (name.startsWith('.bash') || const {'.profile', '.zshrc', '.zprofile', '.zshenv'}.contains(name)) {
    return ('bash', langBash);
  }
  if (name.contains('nginx') || path.contains('/nginx/')) return ('nginx', langNginx);
  if (name == '.env' || name.startsWith('.env.')) return ('properties', langProperties);
  return switch (extensionOf(name)) {
    'sh' || 'bash' || 'zsh' || 'ksh' => ('bash', langBash),
    'yml' || 'yaml' => ('yaml', langYaml),
    'json' || 'jsonc' || 'webmanifest' => ('json', langJson),
    'conf' ||
    'cfg' ||
    'cnf' ||
    'ini' ||
    'toml' ||
    'service' ||
    'timer' ||
    'socket' ||
    'mount' ||
    'network' ||
    'repo' => ('ini', langIni),
    'properties' || 'env' => ('properties', langProperties),
    'py' => ('python', langPython),
    'js' || 'mjs' || 'cjs' || 'jsx' => ('javascript', langJavascript),
    'ts' || 'tsx' => ('typescript', langTypescript),
    'html' || 'htm' || 'xml' || 'svg' || 'vue' || 'plist' || 'xhtml' => ('xml', langXml),
    'css' || 'scss' || 'less' => ('css', langCss),
    'md' || 'markdown' => ('markdown', langMarkdown),
    'php' => ('php', langPhp),
    'rb' => ('ruby', langRuby),
    'pl' || 'pm' => ('perl', langPerl),
    'lua' => ('lua', langLua),
    'go' => ('go', langGo),
    'rs' => ('rust', langRust),
    'java' => ('java', langJava),
    'kt' || 'kts' => ('kotlin', langKotlin),
    'dart' => ('dart', langDart),
    'c' || 'h' => ('c', langC),
    'cpp' || 'cc' || 'cxx' || 'hpp' => ('cpp', langCpp),
    'cs' => ('csharp', langCsharp),
    'sql' => ('sql', langSql),
    'ps1' || 'psm1' => ('powershell', langPowershell),
    'bat' || 'cmd' => ('dos', langDos),
    'diff' || 'patch' => ('diff', langDiff),
    'log' => ('accesslog', langAccesslog),
    'mk' => ('makefile', langMakefile),
    _ => null,
  };
}

Map<String, TextStyle> codeColours(Brightness brightness) => {
  for (final MapEntry(:key, :value) in (brightness == Brightness.dark ? githubDarkTheme : githubTheme).entries)
    if (key != 'root') key: value,
};

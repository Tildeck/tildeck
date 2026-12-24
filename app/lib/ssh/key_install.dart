import 'dart:convert';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

enum KeyInstallResult { added, alreadyThere }

class KeyInstallException implements Exception {
  const KeyInstallException(this.detail);
  final String detail;

  @override
  String toString() => 'KeyInstallException($detail)';
}

const _added = 'tildeck-key-added';
const _present = 'tildeck-key-present';

bool isWindowsServer(SSHClient client) => client.remoteVersion?.contains('OpenSSH_for_Windows') ?? false;

/// Adds [publicKey] to the account's authorized_keys, or to the file at
/// [path] (which may start with ~).
Future<KeyInstallResult> installKey(SSHClient client, String publicKey, {String path = ''}) async {
  final windows = isWindowsServer(client);
  final session = await client.execute(
    windows ? 'powershell -NoProfile -NonInteractive -EncodedCommand ${windowsScript(publicKey, path)}' : 'sh -s',
  );
  final out = BytesBuilder();
  final err = BytesBuilder();
  final read = Future.wait([session.stdout.forEach(out.add), session.stderr.forEach(err.add)]);
  if (!windows) session.write(utf8.encode(posixScript(publicKey, path)));
  await session.stdin.close();
  await read;
  await session.done;
  session.close();
  final answer = utf8.decode(out.takeBytes(), allowMalformed: true);
  if (answer.contains(_added)) return KeyInstallResult.added;
  if (answer.contains(_present)) return KeyInstallResult.alreadyThere;
  final said = '${utf8.decode(err.takeBytes(), allowMalformed: true)}\n$answer'.trim();
  final windowsError = RegExp(r'<S S="Error">(.*?)(?:_x000D_|</S>)').firstMatch(said)?[1];
  throw KeyInstallException(windowsError ?? said.split('\n').first.trim());
}

({String line, String blob}) _checked(String publicKey) {
  final line = publicKey.trim();
  if (!RegExp(r'^[a-z0-9@.-]+ [A-Za-z0-9+/=]+( [A-Za-z0-9@._+-]+)?$').hasMatch(line)) {
    throw ArgumentError('Not a public key line.');
  }
  return (line: line, blob: line.split(' ')[1]);
}

String posixScript(String publicKey, [String path = '']) {
  final key = _checked(publicKey);
  final file = path.trim().replaceAll("'", r"'\''");
  return '''
set -e
umask 077
line='${key.line}'
blob='${key.blob}'
file='$file'
case "\$file" in
  '') file="\$HOME/.ssh/authorized_keys"; own=1 ;;
  '~/'*) file="\$HOME/\${file#??}" ;;
esac
dir=\$(dirname "\$file")
[ -d "\$dir" ] || mkdir -p "\$dir"
[ -e "\$file" ] || : > "\$file"
if grep -v '^[[:space:]]*#' "\$file" | grep -qF "\$blob"; then
  answer=$_present
else
  if [ -s "\$file" ] && [ -n "\$(tail -c 1 "\$file")" ]; then echo >> "\$file"; fi
  printf '%s\\n' "\$line" >> "\$file"
  answer=$_added
fi
if [ -n "\$own" ]; then chmod 700 "\$dir"; chmod 600 "\$file"; fi
if command -v restorecon > /dev/null 2>&1; then restorecon -F "\$file" > /dev/null 2>&1 || true; fi
echo "\$answer"
''';
}

String windowsScript(String publicKey, [String path = '']) {
  final key = _checked(publicKey);
  final script =
      '''
\$ErrorActionPreference='Stop'
\$ProgressPreference='SilentlyContinue'
\$f='${path.trim().replaceAll("'", "''")}'
\$admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]'Administrator')
\$shared=\$false
if(!\$f){if(\$admin){\$f="\$env:ProgramData\\ssh\\administrators_authorized_keys";\$shared=\$true}else{\$f="\$env:USERPROFILE\\.ssh\\authorized_keys"}}
elseif(\$f[0] -eq '~'){\$f=\$env:USERPROFILE+\$f.Substring(1)}
\$d=Split-Path -Parent \$f
if(!(Test-Path -LiteralPath \$d)){New-Item -ItemType Directory -Force -Path \$d|Out-Null}
\$t=''
if(Test-Path -LiteralPath \$f){\$t=[IO.File]::ReadAllText(\$f)}
if(\$t -split "`n"|Where-Object{\$_ -notmatch '^\\s*#' -and \$_.Contains('${key.blob}')}){'$_present'}else{
\$b=''
if(\$t -and !\$t.EndsWith("`n")){\$b="`r`n"}
[IO.File]::AppendAllText(\$f,\$b+'${key.line}'+"`r`n")
if(\$shared){icacls \$f /inheritance:r /grant '*S-1-5-32-544:F' /grant '*S-1-5-18:F'|Out-Null}
'$_added'}
''';
  final units = Uint8List(script.length * 2);
  for (var i = 0; i < script.length; i++) {
    units.buffer.asByteData().setUint16(i * 2, script.codeUnitAt(i), Endian.little);
  }
  return base64.encode(units);
}

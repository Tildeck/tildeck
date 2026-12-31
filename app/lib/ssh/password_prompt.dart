import 'dart:math';

const _passwordWords =
    r'(?:password|passphrase|passcode|passwort|mot de passe|contrase\u00f1a|senha|wachtwoord|parola|\u043f\u0430\u0440\u043e\u043b\u044c)';

RegExp _anyCase(String pattern) => RegExp(pattern, caseSensitive: false, unicode: true);

RegExp _questionBeforeArrow(String words) => _anyCase('^(?:[^\\\\/:@]*\\s)?$words\\s*>\$');

final _lineEnd = _anyCase('$_passwordWords[^:\uff1a]{0,60}[:\uff1a]\$');
final _passwordArrow = _questionBeforeArrow(_passwordWords);
final _yesOrNo = _anyCase(r'[\[(](?:yes|y)/(?:no|n)(?:/\[?\w+\]?)*[\])](?:\s*[?:])?$');
final _question = _anyCase('pass|$_passwordWords');
const _oneTimeWords = r'one[- ]?time|einmal\w*|verification|otp|token|authenticator|2fa|duo';
final _oneTimeCode = _anyCase(_oneTimeWords);

const _loginWords = '(?:login|user ?name|user)';
final _loginEnd = _anyCase('$_loginWords\\s*[:\uff1a]\$');
final _loginArrow = _questionBeforeArrow(_loginWords);

const _addressAndFolder = r'\[?[^\s(]+@\S+\s+\S+$';
const _restOfQuestion = r'(?:[),]|:?\s+(?![\s~/])).*';
const _askedFor = '(?:$_passwordWords|$_loginWords|[ht]?otp|$_oneTimeWords|code|pin|mfa)';
final _questionArrow = _anyCase(
  '^(?!$_addressAndFolder)(?:[^\\\\/]*\\s)?'
  '$_askedFor(?:[-/]$_askedFor)*(?:$_restOfQuestion)?:?\\s*>\$',
);

final _shellPrompt = _anyCase(r'^\u279c\s|(?<![0-9#=])[$#%>\p{S}\p{Co}\u00bb\u203a\u03bb\u276f\u2771]$');

const _longestPrompt = 1000;
const _longestYesNoEnd = 500;

bool isShellPrompt(String line) {
  final shown = line.trimRight();
  return shown.length <= _longestPrompt &&
      _shellPrompt.hasMatch(shown) &&
      !_questionArrow.hasMatch(shown) &&
      !isYesNoQuestion(shown);
}

bool endsLikeUnixShell(String line) => RegExp(r'[$#%]\s*$').hasMatch(line);

bool isLoginPrompt(String line) => _asks(line, _loginEnd, _loginArrow);

bool isPasswordPrompt(String line) => _asks(line, _lineEnd, _passwordArrow);

bool _asks(String line, RegExp withColon, RegExp withArrow) {
  final shown = line.trimRight();
  if (shown.length > _longestPrompt) return false;
  return withColon.hasMatch(shown) || withArrow.hasMatch(shown);
}

bool asksForAccountPassword(String question) => _question.hasMatch(question) && !_oneTimeCode.hasMatch(question);

bool isYesNoQuestion(String line) {
  final shown = line.trimRight();
  return _yesOrNo.hasMatch(shown.substring(max(0, shown.length - _longestYesNoEnd)));
}

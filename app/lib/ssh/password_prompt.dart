const _passwordWords =
    r'(?:password|passphrase|passcode|passwort|mot de passe|contrase\u00f1a|senha|wachtwoord|parola|\u043f\u0430\u0440\u043e\u043b\u044c)';

RegExp _anyCase(String pattern) => RegExp(pattern, caseSensitive: false, unicode: true);

final _lineEnd = _anyCase('$_passwordWords[^:\uff1a]{0,60}[:\uff1a]\$');
final _yesOrNo = _anyCase(r'[\[(](?:yes|y)/(?:no|n)(?:/\[?\w+\]?)*[\])]\s*[?:]?\s*$');
final _question = _anyCase('pass|$_passwordWords');
final _oneTimeCode = _anyCase('one[- ]?time|einmal|verification|otp|token|authenticator|2fa|duo');

final _loginEnd = _anyCase('(?:login|user ?name|user)\\s*[:\uff1a]\$');

bool isLoginPrompt(String line) => _loginEnd.hasMatch(line.trimRight());

bool isPasswordPrompt(String line) => _lineEnd.hasMatch(line.trimRight());

bool asksForAccountPassword(String question) => _question.hasMatch(question) && !_oneTimeCode.hasMatch(question);

bool isYesNoQuestion(String line) => _yesOrNo.hasMatch(line);

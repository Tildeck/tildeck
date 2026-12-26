class Repeated {
  Repeated(this._work);

  final Future<void> Function() _work;
  Future<void>? _running;
  var _again = false;

  Future<void> run() {
    _again = true;
    return _running ??= _untilDone().whenComplete(() => _running = null);
  }

  Future<void> _untilDone() async {
    while (_again) {
      _again = false;
      await _work();
    }
  }
}

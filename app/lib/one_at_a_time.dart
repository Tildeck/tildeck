class OneAtATime {
  Future<void> _last = Future.value();

  Future<T> run<T>(Future<T> Function() work) {
    final result = _last.then((_) => work());
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }
}

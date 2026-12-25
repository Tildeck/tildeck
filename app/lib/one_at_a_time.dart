class OneAtATime {
  Future<void>? _last;

  Future<T> run<T>(Future<T> Function() work) {
    final result = (_last ?? Future<void>.value()).then((_) => work());
    late final Future<void> settled;
    void leave() {
      if (identical(_last, settled)) _last = null;
    }

    _last = settled = result.then((_) => leave(), onError: (_) => leave());
    return result;
  }
}

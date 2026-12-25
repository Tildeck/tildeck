abstract interface class CommandDraft {
  bool get isReady;

  bool get hasSeveralLines;

  void insert(String text);

  void replace(String command);

  String? takeSingleLine();
}

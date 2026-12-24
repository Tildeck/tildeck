import '../l10n/app_localizations.dart';
import '../vault/models.dart';

String cloudProblemText(AppLocalizations t, CloudProblem problem) {
  final text = switch (problem.kind) {
    CloudProblemKind.wrongKey => t.cloudProblemWrongKey,
    CloudProblemKind.noPermission => t.cloudProblemNoPermission,
    CloudProblemKind.limit => t.cloudProblemLimit,
    CloudProblemKind.regionOff => t.cloudProblemRegionOff,
    CloudProblemKind.expired => t.cloudProblemExpired,
    CloudProblemKind.noConnection => t.cloudProblemNoConnection,
    CloudProblemKind.slow => t.cloudProblemSlow,
    CloudProblemKind.imagesUnread => t.cloudProblemImagesUnread,
    CloudProblemKind.unexpected => t.cloudProblemUnexpected,
  };
  const startLtr = '\u2066', end = '\u2069';
  final code = problem.code.isEmpty ? '' : ' $startLtr(${problem.code})$end';
  return problem.scope.isEmpty ? '$text$code' : '$startLtr${problem.scope}$end: $text$code';
}

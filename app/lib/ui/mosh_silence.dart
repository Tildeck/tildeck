import '../l10n/app_localizations.dart';

String lastContactText(AppLocalizations t, Duration silence) => silence.inMinutes < 2
    ? t.lastContactSeconds(silence.inSeconds)
    : silence.inHours < 2
    ? t.lastContactMinutes(silence.inMinutes)
    : t.lastContactHours(silence.inHours);

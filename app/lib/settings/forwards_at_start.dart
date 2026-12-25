import '../vault/models.dart';
import 'device_settings.dart';

extension ForwardsAtStart on DeviceSettings {
  bool startsHere(PortForwardEntry rule) => forwardsAtStart?.contains(rule.id) ?? rule.autoStart;

  DeviceSettings startingHere(String id, {required bool on, required Iterable<PortForwardEntry> rules}) => copyWith(
    forwardsAtStart: {
      for (final rule in rules)
        if (rule.id != id && startsHere(rule)) rule.id,
      if (on) id,
    },
  );
}

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';

/// Explicit positive fixtures. New purposes must get their own tests.
List<String> privacyFixture(Set<AiExtra> uses) {
  final data = uses.map((e) => e.data).toSet();
  var privacy = const AiPrivacy.none().withAccess(data);
  for (final category in data) {
    privacy = privacy.withRule(
      category,
      AiBookRule(uses: uses.where((u) => u.data == category).toSet()),
    );
  }
  return privacy.toPreference();
}

Future<void> allowUses(Set<AiExtra> uses) async {
  final prefs = Prefs();
  for (final data in uses.map((e) => e.data).toSet()) {
    final rule = prefs.aiPrivacy.rule(data);
    await prefs.saveAiBookRule(
      data,
      rule.change(uses: {...rule.uses, ...uses.where((e) => e.data == data)}),
    );
  }
}

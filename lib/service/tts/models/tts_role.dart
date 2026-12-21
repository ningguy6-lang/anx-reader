enum TtsRoleMode { off, direct, assisted }

const narratorRole = 'narrator';

typedef TtsSpeakerChoice = ({String name, Set<String> aliases});

bool validRoleName(String name) =>
    name.isNotEmpty &&
    name == name.trim() &&
    name.length <= 40 &&
    name != narratorRole &&
    !name.contains(RegExp(r'[\x00-\x1f\x7f]'));

/// Keep the inferred settings separate so edits survive reclassification and
/// resetting a role never requires a new model request.
class TtsRoleProfile {
  const TtsRoleProfile(
    this.name, {
    this.autoVoice,
    this.autoPrompt = '',
    this.rate = 1,
    this.pitch = 1,
    this.voiceOverride,
    this.promptOverride,
    this.aliases = const {},
    this.pinned = false,
    this.hasVoiceProfile = true,
  });

  final String name;
  final String? autoVoice, voiceOverride, promptOverride;
  final String autoPrompt;
  final double rate, pitch;
  final Set<String> aliases;
  // A manual merge or split protects the identity even without a voice edit.
  final bool pinned;
  final bool hasVoiceProfile;

  bool get customized => voiceOverride != null || promptOverride != null;
  String get prompt => promptOverride ?? autoPrompt;
  String? get voice => voiceOverride ?? autoVoice;

  TtsRoleProfile edit(String? voice, String? prompt) => TtsRoleProfile(
    name,
    autoVoice: autoVoice,
    autoPrompt: autoPrompt,
    rate: rate,
    pitch: pitch,
    voiceOverride: voice,
    promptOverride: prompt,
    aliases: aliases,
    pinned: pinned,
    hasVoiceProfile: hasVoiceProfile,
  );

  TtsRolePart render(String text, String narrator, {String? cue}) =>
      TtsRolePart(
        text,
        speaker: name,
        cue: cue,
        voice: voice ?? (narrator.isEmpty ? null : narrator),
        prompt: prompt,
        rate: rate,
        pitch: pitch,
      );
}

/// Only [text] is spoken. Voice IDs come from the engine, never from AI.
class TtsRolePart {
  const TtsRolePart(
    this.text, {
    this.speaker = narratorRole,
    this.cue,
    this.voice,
    this.prompt = '',
    this.rate = 1,
    this.pitch = 1,
  });

  final String text;
  final String speaker;
  final String? cue;
  final String? voice;
  final String prompt;
  final double rate;
  final double pitch;

  double rateFor(double base) => (base * rate).clamp(0.0, 2.0);
  double pitchFor(double base) => (base * pitch).clamp(0.5, 2.0);
}

class TtsRoleLine {
  const TtsRoleLine(
    this.text,
    this.parts, {
    this.location,
    this.before = const [],
    this.continuation,
  });
  final String text;
  final List<TtsRolePart> parts;
  final String? location;
  final List<String> before;
  // State immediately after this sentence, before any look-ahead.
  final ({String? closing, int turn})? continuation;
}

/// A particular audible turn, never a prefetched clip or a settings sample.
class TtsSpeaking {
  const TtsSpeaking(this.line, this.index);
  final TtsRoleLine line;
  final int index;
  TtsRolePart get part => line.parts[index];
  int get offset => line.parts.take(index).fold(0, (n, p) => n + p.text.length);
}

/// Offsets refer to the original sentence, independent of later model splits.
/// Only the local lookup uses the position digest. No book text is stored.
class TtsSpeakerEdit {
  const TtsSpeakerEdit({
    required this.location,
    required this.start,
    required this.end,
    required this.guessed,
    required this.speaker,
    required this.before,
    this.cue,
  });

  final String? location;
  final int start, end;
  final String guessed, speaker;
  final String? cue;
  final List<String> before;
}

/// A single synthesis request can contain several voices for engines with
/// native dialogue support. Check liveness again after loading credentials.
class TtsRoleRequest {
  const TtsRoleRequest(this.parts, this.active);
  final List<TtsRolePart> parts;
  final bool Function() active;
}

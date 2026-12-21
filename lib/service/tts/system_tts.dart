import 'package:anx_reader/utils/platform_utils.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/tts/narration_tts.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/tts_roles.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_tts/flutter_tts.dart';

class SystemTts extends NarrationTts {
  static final SystemTts _instance = SystemTts._internal();

  factory SystemTts() {
    return _instance;
  }

  SystemTts._internal();

  final FlutterTts flutterTts = FlutterTts();
  @override
  final backend = SystemTtsProvider();
  final _roleVoices = <String, String>{};
  String _roleNarrator = '';
  Object? _sample;

  bool get isLinux => AnxPlatform.isLinux;

  @override
  set volume(double value) {
    Prefs().ttsVolume = value;
    restart();
  }

  @override
  set pitch(double value) {
    Prefs().ttsPitch = value;
    restart();
  }

  @override
  set rate(double value) {
    Prefs().ttsRate = value;
    restart();
  }

  @override
  Future<void> preparePlayback() async {
    if (isLinux) throw UnsupportedError('System TTS unavailable');
    await flutterTts.awaitSpeakCompletion(true);
    // Android only resolves speak() on utterance completion in QUEUE_FLUSH.
    if (AnxPlatform.isAndroid) await flutterTts.setQueueMode(0);
    await flutterTts.setVolume(volume);
    await flutterTts.setSpeechRate(rate);
    await flutterTts.setPitch(pitch);
    final selected = backend.getSelectedVoice();
    if (selected.isEmpty &&
        _roleVoices.isNotEmpty &&
        (AnxPlatform.isAndroid || AnxPlatform.isIOS)) {
      await _ignoreMissingPlugin(() => flutterTts.clearVoice());
    } else {
      await _applyVoice(selected.isEmpty ? _roleNarrator : selected);
    }
  }

  @override
  Future<TtsCast> createCast() async {
    final voices = await getVoices();
    var narrator = backend.getSelectedVoice();
    if (narrator.isEmpty && AnxPlatform.isAndroid) {
      final voice = await _ignoreMissingPlugin(
        () => flutterTts.getDefaultVoice,
      );
      if (voice is Map && voice['name'] is String) narrator = voice['name'];
    }
    if (narrator.isEmpty) {
      final language =
          WidgetsBinding.instance.platformDispatcher.locale.languageCode;
      narrator =
          voices
              .where((v) => v.locale.split('-').first == language)
              .firstOrNull
              ?.shortName ??
          '';
    }
    _roleVoices
      ..clear()
      ..addEntries(voices.map((v) => MapEntry(v.shortName, v.locale)));
    _roleNarrator = narrator;
    // With an unknown device voice, preserve the default language and use pitch.
    return TtsCast(
      narrator,
      _roleVoices.containsKey(narrator) ? voices : const [],
    );
  }

  @override
  Future<void> playRoles(
    TtsRoleLine line,
    TtsRoleLine? next,
    bool Function() active,
  ) async {
    // flutter_tts owns one native output channel. Wait for utterance completion
    // before changing its voice, even when several actors share a sentence.
    for (final (index, part) in line.parts.indexed) {
      if (!active()) return;
      final locale = _roleVoices[part.voice];
      if (locale != null) {
        await flutterTts.setVoice({'name': part.voice!, 'locale': locale});
      }
      if (!active()) return;
      await flutterTts.setPitch(part.pitchFor(pitch));
      if (!active()) return;
      await flutterTts.setSpeechRate(part.rateFor(rate));
      if (!active()) return;
      announceSpeaker(line, index);
      await playSentence(part.text, active);
    }
  }

  /// Apply the voice by shortName
  Future<void> _applyVoice(String? voiceShortName) async {
    if (voiceShortName == null || voiceShortName.isEmpty) {
      return;
    }

    try {
      // Get all voices to find the matching one
      final voices = await flutterTts.getVoices;
      if (voices is List) {
        for (var voice in voices) {
          final map = Map<String, dynamic>.from(voice);
          if (map['name'] == voiceShortName) {
            // flutter_tts setVoice expects a Map with 'name' and 'locale'
            await flutterTts.setVoice({
              'name': map['name'],
              'locale': map['locale'],
            });
            return;
          }
        }
      }
    } catch (e) {
      // Fallback: try to set voice directly (some platforms support this)
      // Ignore errors if voice not found
    }
  }

  @override
  Future<void> previewRole(TtsRolePart sample) async {
    if (_sample != null) await stopRolePreview();
    if (isPlaying) return;
    final token = _sample = Object();
    bool active() => _sample == token && !isPlaying;
    try {
      await createCast();
      if (!active()) return;
      if (sample.voice != null && !_roleVoices.containsKey(sample.voice)) {
        throw StateError('Voice unavailable');
      }
      await preparePlayback();
      if (!active()) return;
      await playRoles(TtsRoleLine(sample.text, [sample]), null, active);
    } finally {
      if (_sample == token) _sample = null;
    }
  }

  @override
  Future<void> stopRolePreview() async {
    if (_sample == null) return;
    _sample = null;
    await cancelPlayback();
  }

  Future<void> speakWithVoice(String content, String? voiceShortName) async {
    await stop();
    await preparePlayback();
    await _applyVoice(voiceShortName);
    await flutterTts.speak(content);
  }

  @override
  Future<void> playSentence(String text, bool Function() active) async {
    if (await flutterTts.speak(text) == 0 && active()) {
      throw StateError('Speech interrupted');
    }
  }

  @override
  Future<void> cancelPlayback() async {
    if (!isLinux) await _ignoreMissingPlugin(() => flutterTts.stop());
  }

  @override
  Future<List<TtsVoice>> getVoices() async {
    if (isLinux) {
      return [];
    }
    try {
      dynamic voices = await flutterTts.getVoices;
      if (voices is List) {
        return voices.map((e) {
          final map = Map<String, dynamic>.from(e);
          return TtsVoice(
            shortName: map['name'] ?? '',
            name: map['name'] ?? '',
            locale: map['locale']?.replaceAll('_', '-') ?? '',
            gender: map['gender']?.toString().toLowerCase() ?? '',
            rawData: map,
          );
        }).toList();
      }
      return [];
    } catch (e) {
      return [];
    }
  }

  Future<T?> _ignoreMissingPlugin<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on MissingPluginException {
      return null;
    }
  }
}

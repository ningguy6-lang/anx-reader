import 'dart:convert';
import 'dart:typed_data';

import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/tts_service.dart';
import 'package:anx_reader/service/tts/tts_service_provider.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/service/voice/speech_transport.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;

class CloudTts extends TtsServiceProvider {
  CloudTts(this.service, {DeviceStore? store, this.client = createSpeechClient})
    : _store = store ?? SystemDeviceStore.tts(service.name);

  static final providers = {
    for (final service in _voices.keys) service: CloudTts(service),
  };

  @override
  final TtsService service;
  @override
  bool get supportsDialogue => service == TtsService.elevenlabs;
  @override
  bool get supportsVoicePrompt => service == TtsService.doubao;
  final DeviceStore _store;
  final http.Client Function() client;
  String? _key;
  int _revision = 0;

  bool? _keyPresent;

  Future<bool?> keyStatus({bool check = false}) async {
    if (_key != null) return true;
    if (!check && SystemDeviceStore.deferSettingsRead(_store)) {
      return _keyPresent;
    }
    final revision = _revision;
    final present = (await _store.read())?.isNotEmpty == true;
    if (_revision == revision) _keyPresent = present;
    return _key != null ? true : _keyPresent;
  }

  Future<void> saveKey(String value) async {
    final key = value.trim();
    if (key.isEmpty || key.contains(RegExp(r'\s'))) throw SpeechError.auth;
    await _store.write(key);
    _revision++;
    _key = key;
  }

  Future<void> clearKey() async {
    _revision++;
    _key = null;
    _keyPresent = null;
    await _store.delete();
    _keyPresent = false;
  }

  static const _voices = {
    TtsService.doubao: [
      TtsVoice(
        shortName: 'zh_female_vv_uranus_bigtts',
        name: 'Vivi',
        locale: 'zh-CN',
        gender: 'female',
      ),
      TtsVoice(
        shortName: 'zh_male_m191_uranus_bigtts',
        name: '云舟',
        locale: 'zh-CN',
        gender: 'male',
      ),
      TtsVoice(
        shortName: 'zh_female_xiaohe_uranus_bigtts',
        name: '小何',
        locale: 'zh-CN',
        gender: 'female',
      ),
      TtsVoice(
        shortName: 'zh_male_xuanyijieshuo_uranus_bigtts',
        name: '悬疑解说',
        locale: 'zh-CN',
        gender: 'male',
      ),
      TtsVoice(
        shortName: 'zh_female_shaoergushi_uranus_bigtts',
        name: '少儿故事',
        locale: 'zh-CN',
        gender: 'female',
      ),
    ],
    TtsService.minimax: [
      TtsVoice(
        shortName: 'male-qn-qingse',
        name: '青涩青年',
        locale: 'zh-CN',
        gender: 'male',
      ),
      TtsVoice(
        shortName: 'female-yujie',
        name: '御姐',
        locale: 'zh-CN',
        gender: 'female',
      ),
      TtsVoice(
        shortName: 'female-shaonv',
        name: '少女',
        locale: 'zh-CN',
        gender: 'female',
      ),
    ],
    TtsService.elevenlabs: [
      TtsVoice(
        shortName: '6WwXjDDEMyNmFG95zycZ',
        name: 'Eldrin',
        locale: 'en-GB',
        gender: 'male',
      ),
      TtsVoice(
        shortName: 'g7LVvkPWALzPxOQbF6OE',
        name: 'Jade',
        locale: 'en-US',
        gender: 'female',
      ),
    ],
  };

  @override
  Future<List<TtsVoice>> getVoices() async => _voices[service]!;

  @override
  String getSelectedVoice() {
    final selected = super.getSelectedVoice();
    final voices = _voices[service]!;
    return voices.any((v) => v.shortName == selected)
        ? selected
        : voices.first.shortName;
  }

  @override
  String getLabel(BuildContext context) => switch (service) {
    TtsService.doubao =>
      Localizations.localeOf(context).languageCode == 'zh'
          ? '豆包 2.0'
          : 'Doubao 2.0',
    TtsService.minimax => 'MiniMax',
    TtsService.elevenlabs => 'ElevenLabs',
    _ => throw StateError('Unsupported service'),
  };

  @override
  Future<Uint8List> speak(
    String text,
    String? voice,
    double rate,
    double pitch, {
    bool preview = false,
    TtsRoleRequest? role,
    String? bookKey,
  }) async {
    final revision = _revision;
    final key = _key ?? await _store.read();
    if (revision != _revision || key == null || key.isEmpty) {
      throw SpeechError.auth;
    }
    _key = key;
    final speaker = resolveVoice(voice);
    if (!_voices[service]!.any((v) => v.shortName == speaker) ||
        text.trim().isEmpty) {
      throw SpeechError.empty;
    }
    final speed = (rate / 0.6).clamp(0.5, 2.0);
    final String url;
    final Map<String, String> headers;
    final Map<String, Object> body;
    switch (service) {
      case TtsService.doubao:
        url = 'https://openspeech.bytedance.com/api/v3/tts/unidirectional';
        headers = {'X-Api-Key': key, 'X-Api-Resource-Id': 'seed-tts-2.0'};
        body = {
          'req_params': {
            'text': text,
            'speaker': speaker,
            if (role != null && role.parts.first.prompt.isNotEmpty)
              'additions': jsonEncode({
                'context_texts': [role.parts.first.prompt],
              }),
            'audio_params': {
              'format': 'mp3',
              'sample_rate': 24000,
              'speech_rate': ((speed - 1) * 100).round(),
            },
          },
        };
      case TtsService.minimax:
        url = 'https://api.minimax.cn/v1/t2a_v2';
        headers = {'Authorization': 'Bearer $key'};
        body = {
          'model': 'speech-2.8-hd',
          'text': text,
          'stream': false,
          'output_format': 'hex',
          'voice_setting': {
            'voice_id': speaker,
            'speed': speed,
            'pitch': ((pitch - 1) * 12).round().clamp(-12, 12),
          },
          'audio_setting': {
            'format': 'mp3',
            'sample_rate': 32000,
            'bitrate': 128000,
            'channel': 1,
          },
        };
      case TtsService.elevenlabs:
        headers = {'xi-api-key': key, 'accept': 'audio/mpeg'};
        if (role != null && role.parts.length > 1) {
          url = 'https://api.elevenlabs.io/v1/text-to-dialogue?output_format=mp3_44100_128';
          body = {
            'model_id': 'eleven_v3',
            'inputs': [
              for (final part in role.parts)
                {'text': part.text, 'voice_id': resolveVoice(part.voice)},
            ],
          };
        } else {
          url =
              'https://api.elevenlabs.io/v1/text-to-speech/$speaker?output_format=mp3_44100_128';
          body = {
            'text': text,
            'model_id': 'eleven_multilingual_v2',
            'voice_settings': {'speed': speed.clamp(0.7, 1.2)},
          };
        }
      default:
        throw StateError('Unsupported service');
    }

    checkNarrationAccess(preview, role, bookKey);
    final transport = client();
    try {
      final request = http.Request('POST', Uri.parse(url))
        ..followRedirects = false
        ..headers.addAll({...headers, 'content-type': 'application/json'})
        ..bodyBytes = utf8.encode(jsonEncode(body));
      final response = await transport
          .send(request)
          .timeout(const Duration(seconds: 25));
      if ([401, 403].contains(response.statusCode)) throw SpeechError.auth;
      if (response.statusCode != 200) throw SpeechError.network;
      final buffer = BytesBuilder(copy: false);
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 15),
      )) {
        if (buffer.length + chunk.length > 16 * 1024 * 1024) {
          throw SpeechError.network;
        }
        buffer.add(chunk);
      }
      final bytes = buffer.takeBytes();
      if (revision != _revision || bytes.isEmpty) throw SpeechError.network;
      if (service == TtsService.elevenlabs) {
        if (!(response.headers['content-type'] ?? '').startsWith('audio/')) {
          throw SpeechError.network;
        }
        return bytes;
      }
      if (service == TtsService.doubao) {
        return _decodeDoubao(utf8.decode(bytes));
      }
      final result = jsonDecode(utf8.decode(bytes));
      if (result['base_resp']['status_code'] != 0) throw SpeechError.network;
      final hex = result['data']['audio'] as String;
      if (hex.isEmpty || hex.length.isOdd) throw SpeechError.network;
      final audio = Uint8List(hex.length ~/ 2);
      for (var i = 0; i < audio.length; i++) {
        audio[i] = int.parse(hex.substring(2 * i, 2 * i + 2), radix: 16);
      }
      return audio;
    } on SpeechError {
      rethrow;
    } catch (_) {
      throw SpeechError.network;
    } finally {
      transport.close();
    }
  }

  // HTTP chunks may split or concatenate JSON objects. Frame by nesting
  // depth so punctuation and escaped quotes in sentence metadata are safe.
  Uint8List _decodeDoubao(String data) {
    final audio = BytesBuilder(copy: false);
    var depth = 0, start = 0;
    var quoted = false, escaped = false, ended = false;
    for (var i = 0; i < data.length; i++) {
      final c = data[i];
      if (depth == 0) {
        if (c.trim().isEmpty) continue;
        if (c != '{' || ended) throw SpeechError.network;
        start = i;
      }
      if (quoted) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          quoted = false;
        }
      } else if (c == '"') {
        quoted = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}' && --depth == 0) {
        final frame = jsonDecode(data.substring(start, i + 1));
        if (frame['code'] == 20000000) {
          ended = true;
        } else if (frame['code'] != 0) {
          throw SpeechError.network;
        }
        if (frame['data'] != null) audio.add(base64Decode(frame['data']));
      }
    }
    if (depth != 0 || audio.isEmpty) throw SpeechError.network;
    return audio.takeBytes();
  }
}

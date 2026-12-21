import 'dart:collection';
import 'dart:convert';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/tts/models/tts_role.dart';
import 'package:anx_reader/service/tts/models/tts_voice.dart';
import 'package:anx_reader/service/tts/tts_role_book.dart';
import 'package:anx_reader/service/tts/tts_role_model.dart';
import 'package:crypto/crypto.dart';

String? _location(String? cfi, String text) => cfi == null || cfi.isEmpty
    ? null
    : sha256.convert(utf8.encode(jsonEncode([cfi, text]))).toString();

typedef _Span = ({String text, String name});

/// Split source text locally so a model response can never insert, drop or
/// reorder words. The same boundaries provide a no-model path for dialogue.
class _Splitter {
  static final _quotes = RegExp(r'[“”「」『』«»"]');
  static final _speaker = RegExp(
    r'(?:^|[\s，。！？；、])([\u3400-\u9fff]{1,8}?|[a-zA-Z][\w-]{0,20})'
    r'(?:(?:轻声|低声|大声|笑着)?(?:说道|说|问道|问|答道|回答|答|喊道|喊|道)| (?:said|asked|replied))?[：:，,]\s*$',
    caseSensitive: false,
  );
  static final _label = RegExp(
    r'^\s*([\u3400-\u9fff]{1,8}|[a-zA-Z][\w-]{0,20})[：:]\s*',
  );
  static final _fullLabel = RegExp(r'^\s*([^：:\n]{1,40}?)\s*[：:]\s*');
  static final _word = RegExp(r'[\p{L}\p{N}\p{S}]', unicode: true);

  String? _quoted;
  String? _closing;
  int _turn = 0;
  String _other() => _turn++ % 2 == 0 ? 'voice1' : 'voice2';

  List<({String text, String name})> split(
    String text,
    bool Function(String) known,
  ) {
    final parts = <({String text, String name})>[];
    var start = 0;
    String? label;
    void add(int end, String name) {
      if (end == start) return;
      final value = text.substring(start, end);
      start = end;
      if (parts.isEmpty && end < text.length && value.trim().isEmpty) {
        start = 0;
        return;
      }
      if (parts.isNotEmpty && !_word.hasMatch(value)) {
        final last = parts.removeLast();
        parts.add((text: last.text + value, name: last.name));
      } else {
        parts.add((text: value, name: name));
      }
    }

    if (_quoted == null) {
      // Explicit names can include spaces, punctuation or non-Latin scripts.
      // Only widen the heuristic when the name is already in this book.
      final full = _fullLabel.firstMatch(text);
      if (full != null && known(full[1]!)) {
        label = full[1]!;
        add(full.end, narratorRole);
      } else {
        final match = _label.firstMatch(text);
        if (match != null) {
          label = _speaker.firstMatch(match[0]!)?[1] ?? match[1];
          add(match.end, narratorRole);
        }
      }
    }
    for (final match in _quotes.allMatches(text)) {
      final mark = match[0]!;
      if (_closing == mark) {
        add(match.end, _quoted!);
        _closing = _quoted = null;
      } else if (_quoted == null) {
        final close = const {
          '“': '”',
          '「': '」',
          '『': '』',
          '«': '»',
          '"': '"',
        }[mark];
        if (close == null) continue;
        final lead = text.substring(start, match.start);
        add(match.start, narratorRole);
        _closing = close;
        _quoted = _speaker.firstMatch(lead)?[1] ?? label ?? _other();
        label = null;
      }
    }
    add(text.length, _quoted ?? label ?? narratorRole);
    return parts;
  }
}

class _Direction {
  const _Direction(this.prompt, this.gender, this.rate, this.pitch);
  final String prompt, gender;
  final double rate, pitch;

  factory _Direction.parse(Map data) {
    final prompt = data['prompt'];
    if (prompt is! String ||
        prompt.trim().isEmpty ||
        prompt.length > 160 ||
        prompt.contains(RegExp(r'[\x00-\x1f<>]'))) {
      throw const FormatException('Invalid voice direction');
    }
    final rate = data['rate'];
    final pitch = data['pitch'];
    return _Direction(
      prompt.trim(),
      switch (data['gender']) {
        'male' => 'male',
        'female' => 'female',
        _ => '',
      },
      rate is num ? rate.clamp(.9, 1.1).toDouble() : 1,
      pitch is num ? pitch.clamp(.85, 1.15).toDouble() : 1,
    );
  }
}

/// A playback session reuses the persisted cast but only shares a bounded
/// list of recent names, never the user's voice IDs or prompts, with the model.
class TtsCast {
  TtsCast(this.narrator, List<TtsVoice> voices) {
    final selected = voices.where((v) => v.shortName == narrator).firstOrNull;
    final language = selected?.locale.split('-').first.toLowerCase();
    final seen = <String>{narrator};
    _voices = voices
        .where(
          (v) =>
              v.shortName.isNotEmpty &&
              (language == null ||
                  language.isEmpty ||
                  v.locale.split('-').first.toLowerCase() == language) &&
              seen.add(v.shortName),
        )
        .toList();
  }

  final String narrator;
  late final List<TtsVoice> _voices;
  final _actors = <String, TtsRoleProfile>{};
  final _new = <String, TtsRoleProfile>{};
  final _aliases = <String, String>{};
  final _pinned = <String>{};
  final _edits = <String, List<TtsSpeakerEdit>>{};
  final _recent = ListQueue<TtsSpeakerEdit>();
  List<TtsSpeakerChoice> get characters {
    final groups = <String, Set<String>>{};
    for (final alias in _aliases.entries) {
      groups.putIfAbsent(alias.value, () => {}).add(alias.key);
    }
    return [
      (name: narratorRole, aliases: const <String>{}),
      for (final name in _actors.keys.toList().reversed)
        (name: name, aliases: groups[name] ?? const <String>{}),
    ];
  }

  TtsRoleBook? _book;
  var _narration = const TtsRoleProfile(narratorRole);

  Future<void> restore(TtsRoleBook book) async {
    _book = book;
    for (final role in await book.load()) {
      if (role.name == narratorRole) {
        _narration = role;
      } else {
        _actors[role.name] = role;
        if (role.pinned || role.customized) _pinned.add(role.name);
        for (final alias in role.aliases) {
          _aliases[alias] = role.name;
        }
      }
    }
    for (final edit in await book.loadEdits()) {
      _rememberEdit(edit);
    }
  }

  String _resolve(String name) => _aliases[name] ?? name;

  void _rememberEdit(TtsSpeakerEdit edit) {
    final location = edit.location;
    if (location != null) {
      bool same(TtsSpeakerEdit old) =>
          location == old.location &&
          edit.start == old.start &&
          edit.end == old.end;
      final edits = _edits.putIfAbsent(location, () => []);
      edits.removeWhere(same);
      edits.add(edit);
      _recent.removeWhere(same);
    }
    final speaker = _resolve(edit.speaker);
    if (speaker != narratorRole) {
      _actors.putIfAbsent(
        speaker,
        () => TtsRoleProfile(speaker, hasVoiceProfile: false),
      );
      _pinned.add(speaker);
    }
    _recent.add(edit);
    if (_recent.length > 6) _recent.removeFirst();
  }

  List<Map<String, Object>> get _feedback => [
    for (final edit in _recent)
      {
        'guessed': _resolve(edit.guessed),
        'speaker': _resolve(edit.speaker),
        if (edit.cue != null) 'label': edit.cue!,
        'after': edit.before.map(_resolve).toList(),
      },
  ];

  Future<TtsRoleLine> correct(TtsSpeaking turn, String name) async {
    name = _resolve(name.trim());
    if (name != narratorRole && !validRoleName(name)) {
      throw const FormatException();
    }
    final line = turn.line;
    final part = turn.part;
    final actor = _assign(name, null);
    final edit = TtsSpeakerEdit(
      location: line.location,
      start: turn.offset,
      end: turn.offset + part.text.length,
      guessed: part.speaker,
      speaker: name,
      cue: part.cue,
      before: [
        ...line.before,
        ...line.parts.take(turn.index).map((p) => p.speaker),
      ].reversed.take(4).toList().reversed.toList(),
    );
    await _book?.saveEdit(edit, actor);
    _rememberEdit(edit);
    _new.remove(name);
    final parts = line.parts.toList();
    parts[turn.index] = actor.render(part.text, narrator, cue: part.cue);
    return TtsRoleLine(
      line.text,
      parts,
      location: line.location,
      before: line.before,
      continuation: line.continuation,
    );
  }

  // Prioritize names actually present, even in books with hundreds of roles.
  // Keep the amount of context sent to the text service bounded.
  (List<String>, Map<String, String>) _context(String excerpt) {
    final mentioned = _aliases.keys.where(excerpt.contains);
    final names = {
      ...mentioned.map(_resolve),
      ..._actors.keys.where(excerpt.contains),
      ..._actors.keys.toList().reversed,
    }.take(48).toList();
    final relevant = {
      ...mentioned,
      ..._aliases.keys.where((key) => names.contains(_aliases[key])),
    }.take(48);
    return (names, {for (final key in relevant) key: _aliases[key]!});
  }

  Future<void> _persist(Map<String, String> aliases) async {
    if (_new.isEmpty && aliases.isEmpty) return;
    final profiles = _new.values.toList();
    _new.clear();
    await _book?.remember(profiles, aliases: aliases);
  }

  TtsRoleProfile _assign(String name, _Direction? direction) {
    if (name == narratorRole) return _narration;
    final existing = _actors.remove(name);
    if (existing != null && existing.hasVoiceProfile) {
      if (direction == null || existing.autoPrompt.isNotEmpty) {
        return _actors[name] = existing;
      }
      return _new[name] = _actors[name] = TtsRoleProfile(
        name,
        autoVoice: existing.autoVoice,
        autoPrompt: direction.prompt,
        rate: direction.rate,
        pitch: direction.pitch,
        voiceOverride: existing.voiceOverride,
        promptOverride: existing.promptOverride,
      );
    }
    final index = _actors.length;
    final used = _actors.values.map((e) => e.voice).toSet();
    final free = _voices.where((v) => !used.contains(v.shortName));
    final voice =
        free
            .where((v) => v.gender.toLowerCase() == direction?.gender)
            .firstOrNull ??
        free.firstOrNull ??
        (_voices.isEmpty || (_voices.length == 1 && index.isOdd)
            ? null
            : _voices[index % _voices.length]);
    final reused = voice == null || used.contains(voice.shortName);
    final base = direction ?? _Direction('', '', index.isEven ? .98 : 1.02, 1);
    final pitch = reused && (base.pitch - 1).abs() < .04
        ? (index.isEven ? .89 : 1.11)
        : base.pitch;
    return _new[name] = _actors[name] = TtsRoleProfile(
      name,
      autoVoice: voice?.shortName ?? (narrator.isEmpty ? null : narrator),
      autoPrompt: base.prompt,
      rate: base.rate,
      pitch: pitch,
    );
  }
}

class TtsRoleSession {
  TtsRoleSession({
    required this.mode,
    required this.cast,
    required this.preview,
    required this.onFallback,
    this.positions,
    String? bookKey,
  }) : _model = TtsRoleModel(bookKey: bookKey ?? cast._book?.bookKey);

  final TtsRoleMode mode;
  final TtsCast cast;
  final Future<List<String>> Function() preview;
  final List<String?> Function()? positions;
  final void Function() onFallback;
  final TtsRoleModel _model;
  final _queue = ListQueue<TtsRoleLine>();
  final _privacy = Prefs().aiPrivacy;
  var _splitter = _Splitter();
  List<String> _previous = const [];
  bool _failed = false;
  bool _cancelled = false;

  TtsRoleLine? get upcoming => _queue.firstOrNull;
  bool get usesModel => mode == TtsRoleMode.assisted && !_failed;

  // Replaying an edited sentence must not reclassify it or use any old
  // predictions for following dialogue. Keep the original model recipient.
  void replay(TtsRoleLine line) {
    _queue.clear();
    _splitter = _Splitter()
      .._turn = line.continuation?.turn ?? 0
      .._closing = line.continuation?.closing;
    if (_splitter._closing != null) {
      _splitter._quoted = line.parts.last.speaker;
    }
    _previous = [
      ...line.before,
      ...line.parts.map((part) => part.speaker),
    ].reversed.take(4).toList().reversed.toList();
  }

  bool _knownLabel(String name) =>
      cast._actors.containsKey(name) || cast._aliases.containsKey(name);

  void cancel() {
    _cancelled = true;
    _model.cancel();
    _queue.clear();
  }

  static const _anonymous = {
    narratorRole,
    'voice1',
    'voice2',
    '旁白',
    '未知',
    '我',
    '你',
    '他',
    '她',
    '它',
    'i',
    'you',
    'he',
    'she',
    'it',
    'they',
    'unknown',
  };

  // Aliases are optional. Bad guesses must not invalidate a valid assignment,
  // create chains, replace existing identities or inject words into the book.
  Map<String, String> _suggestions(
    Object? value,
    String excerpt,
    List<String> speakers,
  ) {
    if (value is! Map || value.length > 48) return {};
    final result = <String, String>{};
    final protected = {
      ...cast._aliases.keys,
      ...cast._aliases.values,
      ...cast._pinned,
    };
    for (final entry in value.entries) {
      final alias = entry.key, name = entry.value;
      if (alias is! String ||
          name is! String ||
          !validRoleName(alias) ||
          !validRoleName(name) ||
          _anonymous.contains(alias.toLowerCase()) ||
          _anonymous.contains(name.toLowerCase()) ||
          protected.contains(alias) ||
          !excerpt.contains(alias)) {
        continue;
      }
      final target = cast._resolve(name);
      if (alias == target ||
          cast._recent.any(
            (edit) =>
                cast._resolve(edit.guessed) == alias &&
                cast._resolve(edit.speaker) == target,
          ) ||
          value.containsKey(target) ||
          !(cast._actors.containsKey(target) || excerpt.contains(target)) ||
          !(speakers.contains(alias) ||
              speakers.contains(name) ||
              speakers.contains(target))) {
        continue;
      }
      result[alias] = target;
    }
    return result;
  }

  // Validate the entire assignment before changing the cast or persisting it.
  List<String> _parse(
    Map<String, dynamic> reply,
    String excerpt,
    List<String> labels,
    Map<String, _Direction> directions,
    Map<String, String> aliases,
    Map<int, String> fixed,
  ) {
    final speakers = (reply['speakers'] as List).cast<String>().toList();
    if (speakers.length != labels.length) throw const FormatException();
    aliases.addAll(_suggestions(reply['aliases'], excerpt, speakers));
    String resolve(String name) => aliases[name] ?? cast._resolve(name);
    for (var i = 0; i < speakers.length; i++) {
      final label = labels[i];
      // Explicit labels that the reader corrected outrank a contradictory
      // guess, even when the model returned a different primary name.
      final linked =
          label != 'voice1' &&
          label != 'voice2' &&
          (cast._pinned.contains(label) ||
              cast._aliases.containsKey(label) ||
              aliases.containsKey(label));
      speakers[i] = fixed[i] ?? resolve(linked ? label : speakers[i]);
    }
    aliases.removeWhere((_, target) => !speakers.contains(target));
    for (final actor in (reply['cast'] ?? const []) as List) {
      final name = actor['name'] as String;
      if (name == narratorRole || !speakers.contains(name)) continue;
      if (!validRoleName(name)) throw const FormatException();
      directions[name] = _Direction.parse(actor as Map);
    }
    if (speakers.any(
      (s) =>
          s != narratorRole &&
          !directions.containsKey(s) &&
          !cast._actors.containsKey(s),
    )) {
      throw const FormatException();
    }
    return speakers;
  }

  Future<TtsRoleLine?> take(String text, bool Function() active) async {
    bool current() => !_cancelled && active();
    if (!current()) return null;
    void requireAccess() {
      if (mode != TtsRoleMode.assisted) return;
      if ((cast._book != null && cast._book!.bookKey != _model.bookKey) ||
          !Prefs().aiPrivacy.stillAllows(AiData.bookText, _privacy)) {
        throw const AiPrivacyDenied(AiData.bookText);
      }
      _privacy.require(
        AiData.bookText,
        bookKey: _model.bookKey,
        extra: AiExtra.narration,
      );
    }

    requireAccess();
    final currentLocation = _location(positions?.call().firstOrNull, text);
    if (upcoming?.text == text && upcoming?.location == currentLocation) {
      return _queue.removeFirst();
    }
    if (_queue.isNotEmpty) {
      _queue.clear();
      _splitter = _Splitter();
      _previous = const [];
    }
    final source = [text];
    var length = text.length;
    for (final next in (await preview()).take(7)) {
      if (next.isEmpty || length + next.length > 1200) break;
      source.add(next);
      length += next.length;
    }
    if (!current()) return null;
    final ranges = positions?.call() ?? const [];
    final locations = [
      for (var i = 0; i < source.length; i++)
        _location(ranges.elementAtOrNull(i), source[i]),
    ];
    final fixed = <int, String>{};
    final lines = <List<_Span>>[];
    final continuations = <({String? closing, int turn})>[];
    var count = 0;
    for (var i = 0; i < source.length; i++) {
      final edits = cast._edits[locations[i]];
      final line = <_Span>[];
      var offset = 0;
      for (final span in _splitter.split(source[i], _knownLabel)) {
        final end = offset + span.text.length;
        // A new split or a different provider can move the part boundaries.
        // Cut at the original edit boundaries before mapping speaker IDs.
        final cuts = <int>{end};
        if (edits != null) {
          for (final edit in edits) {
            if (edit.start > offset && edit.start < end) cuts.add(edit.start);
            if (edit.end > offset && edit.end < end) cuts.add(edit.end);
          }
        }
        for (final cut in cuts.toList()..sort()) {
          final edit = edits?.reversed
              .where((e) => e.start <= offset && cut <= e.end)
              .firstOrNull;
          if (edit != null) fixed[count] = cast._resolve(edit.speaker);
          line.add((text: source[i].substring(offset, cut), name: span.name));
          offset = cut;
          count++;
        }
      }
      if (_splitter._closing != null && fixed.containsKey(count - 1)) {
        _splitter._quoted = fixed[count - 1];
      }
      continuations.add((closing: _splitter._closing, turn: _splitter._turn));
      lines.add(line);
    }
    final spans = lines.expand((line) => line).toList();
    final labels = spans.map((part) => part.name).toList();
    var speakers = labels.map(cast._resolve).toList();
    final aliases = <String, String>{};
    final directions = <String, _Direction>{};
    if (usesModel && length <= 1200 && spans.length <= 80) {
      try {
        requireAccess();
        final excerpt = source.join('\n');
        final (known, links) = cast._context(excerpt);
        final reply = await _model.classify(
          parts: spans.map((s) => s.text).toList(),
          known: known,
          aliases: links,
          keepSeparate: known.where(cast._pinned.contains).toList(),
          corrections: cast._feedback,
          fixedSpeakers: fixed,
          needsDirections: known
              .where(
                (name) =>
                    cast._actors[name]!.autoPrompt.isEmpty &&
                    cast._actors[name]!.promptOverride == null,
              )
              .toList(),
          previous: _previous,
          active: current,
        );
        if (!current()) return null;
        requireAccess();
        speakers = _parse(reply, excerpt, labels, directions, aliases, fixed);
        cast._aliases.addAll(aliases);
        for (final alias in aliases.keys) {
          cast._actors.remove(alias);
        }
      } on AiPrivacyDenied {
        rethrow;
      } catch (_) {
        if (!current()) return null;
        aliases.clear();
        directions.clear();
        _failed = true;
        onFallback();
      }
    }
    fixed.forEach((index, name) => speakers[index] = name);
    var index = 0;
    for (var i = 0; i < lines.length; i++) {
      final parts = <TtsRolePart>[];
      for (final span in lines[i]) {
        final name = speakers[index];
        final actor = cast._assign(name, directions[name]);
        // Keep even adjacent equal assignments separately correctable. A
        // model may have assigned the same voice to a label and its quote.
        parts.add(
          actor.render(
            span.text,
            cast.narrator,
            cue: _anonymous.contains(span.name) ? null : span.name,
          ),
        );
        index++;
      }
      _queue.add(
        TtsRoleLine(
          source[i],
          parts,
          location: locations[i],
          before: _previous,
          continuation: continuations[i],
        ),
      );
      _previous = [
        ..._previous,
        ...parts.map((p) => p.speaker),
      ].reversed.take(4).toList().reversed.toList();
    }
    await cast._persist(aliases);
    if (!current()) return null;
    return _queue.removeFirst();
  }
}

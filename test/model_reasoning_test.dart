import 'dart:convert';

import 'package:anx_reader/enums/ai_reasoning_effort.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/model_reasoning.dart';
import 'package:flutter_test/flutter_test.dart';

typedef E = AiReasoningEffort;

const deepSeek = AiProvider(
  id: 'one',
  title: 'Example',
  protocol: AiProtocol.openai,
  url: 'https://api.deepseek.com/v1/chat/completions',
  model: 'deepseek-flash',
);

void main() {
  test(
    'effort survives model switches, storage and resetting a single model',
    () {
      final first = deepSeek.chooseEffort(E.max);
      final second = first.chooseModel('deepseek-v4-pro');
      expect(second.effort, E.auto);
      final saved = AiProvider.fromJson(
        jsonDecode(jsonEncode(second.chooseEffort(E.low))),
      );
      expect(saved.effort, E.low);
      final back = saved.chooseModel(deepSeek.model);
      expect(back.effort, E.max);
      final reset = back.chooseEffort(E.auto);
      expect(reset.modelEfforts, {'deepseek-v4-pro': 'low'});
      expect(
        reset.chooseModel('deepseek-v4-pro').chooseModel(deepSeek.model).effort,
        E.auto,
      );
      expect(() => first.chooseEffort(E.medium), throwsArgumentError);
    },
  );

  test(
    'model and API must match, unknown or obsolete settings send no parameters',
    () {
      for (final p in [
        deepSeek.copyWith(reasoningEffort: E.medium),
        deepSeek
            .chooseEffort(E.high)
            .copyWith(url: 'https://api.deepseek.com.invalid/v1'),
        deepSeek.chooseEffort(E.high).copyWith(model: 'unknown'),
        deepSeek.chooseEffort(E.high).copyWith(protocol: AiProtocol.claude),
        deepSeek
            .chooseEffort(E.high)
            .copyWith(url: 'https://api.openai.com/v1', model: 'gpt-4o-mini'),
      ]) {
        final body = <String, dynamic>{};
        p.applyReasoning(body);
        expect(body, isEmpty);
        expect(p.effort, E.auto);
      }
    },
  );

  test('OpenAI chat and Claude adaptive use their own wire fields', () {
    final gpt = deepSeek.copyWith(
      url: 'https://api.openai.com/v1',
      model: 'gpt-5.4-2026-03-05',
    );
    final body = <String, dynamic>{};
    gpt.chooseEffort(E.xhigh).applyReasoning(body);
    expect(body, {'reasoning_effort': 'xhigh'});
    expect(gpt.chooseModel('o3-mini').levels, isNot(contains(E.none)));
    final claude = deepSeek.copyWith(
      protocol: AiProtocol.claude,
      url: 'https://api.anthropic.com/v1/messages',
      model: 'claude-sonnet-4-6',
    );
    expect(claude.levels, isNot(contains(E.xhigh)));
    final request = <String, dynamic>{
      'output_config': {'format': 'preserved'},
    };
    claude.chooseEffort(E.max).applyReasoning(request);
    expect(request, {
      'thinking': {'type': 'adaptive'},
      'output_config': {'format': 'preserved', 'effort': 'max'},
    });
  });

  test(
    'Gemini uses budgets or levels and preserves other generation options',
    () {
      final flash = deepSeek.copyWith(
        protocol: AiProtocol.gemini,
        url: 'https://generativelanguage.googleapis.com',
        model: 'gemini-2.5-flash',
      );
      final body = <String, dynamic>{
        'generationConfig': {'temperature': 1},
      };
      flash.chooseEffort(E.none).applyReasoning(body);
      expect(body['generationConfig'], {
        'temperature': 1,
        'thinkingConfig': {'thinkingBudget': 0},
      });
      expect(
        flash.chooseModel('gemini-2.5-pro').levels,
        isNot(contains(E.none)),
      );
      flash
          .chooseModel('gemini-3-flash-preview')
          .chooseEffort(E.minimal)
          .applyReasoning(body);
      expect(body['generationConfig'], {
        'temperature': 1,
        'thinkingConfig': {'thinkingLevel': 'minimal'},
      });
    },
  );

  test('toggle-only providers do not advertise effort levels', () {
    final qwen = deepSeek.copyWith(
      url: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      model: 'qwen-plus',
    );
    final ark = deepSeek.copyWith(
      url: 'https://ark.cn-beijing.volces.com/api/v3',
      model: 'doubao-seed-2-0-pro',
    );
    expect(qwen.levels, [E.auto, E.none, E.enabled]);
    expect(ark.levels, qwen.levels);
    final body = <String, dynamic>{};
    qwen.chooseEffort(E.enabled).applyReasoning(body);
    expect(body, {'enable_thinking': true});
    body.clear();
    ark.chooseEffort(E.none).applyReasoning(body);
    expect(body, {
      'thinking': {'type': 'disabled'},
    });
  });
}

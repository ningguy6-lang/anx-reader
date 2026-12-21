import 'dart:async';

import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/models/ai_provider.dart';
import 'package:anx_reader/service/ai/index.dart';
import 'package:anx_reader/service/ai/langchain_runner.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:anx_reader/utils/ai_reasoning_parser.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:langchain_core/chat_models.dart';

/// The task contract is independent of the saved template and book data.
extension PromptTask on AiPrompts {
  List<String> get slots => switch (this) {
    AiPrompts.test => const ['language_locale'],
    AiPrompts.summaryThePreviousContent => const ['previous_content'],
    AiPrompts.translate => const [
      'from_locale',
      'to_locale',
      'contextText',
      'text',
    ],
    AiPrompts.fullTextTranslate => const ['from_locale', 'to_locale', 'text'],
    _ => const [],
  };

  String get _task => switch (this) {
    AiPrompts.summaryTheChapter => '总结当前章节，仅基于本章内容，不推测后文。',
    AiPrompts.summaryTheBook => '根据目录和能查到的章节总结整本书，材料不足时说明局限。',
    AiPrompts.summaryThePreviousContent => '打开书时回顾给定的前文，帮助读者接续阅读。',
    AiPrompts.translate => '划词翻译。只翻译选文，参考上下文用于消歧。源语言为 Auto 时自动识别。',
    AiPrompts.fullTextTranslate => '全文翻译。翻译所给文本，保留段落和格式，只输出译文。',
    AiPrompts.mindmap => '绘制本章思维导图。提示词须要求调用 mindmap_draw 工具，以 title 传入标题、hierarchicalList 传入缩进的项目列表。',
    AiPrompts.readingAnalysis => '分析所附的阅读统计。依据真实数据，不把时长等同于理解程度。',
    AiPrompts.test => '测试 AI 配置。让模型按指定语言简短回复以确认连接，不调用工具。',
  };
}

/// One explicit action, one request to the pinned default chat recipient.
class PromptDraft {
  static const maxRequirements = 1000;

  PromptDraft(AiProvider recipient, {required bool Function() active})
    : _job = ReadingJob(
        recipient,
        grants: const {ReadingGrant.promptTemplate},
        active: active,
        maxCharacters: 8000,
      );

  final ReadingJob _job;
  final _runner = CancelableLangchainRunner();

  Future<String> generate(
    AiPrompts task, {
    required String requirements,
    required bool chinese,
  }) async {
    const grant = ReadingGrant.promptTemplate;
    try {
      _job.require(grant);
      final effect = requirements.trim();
      if (effect.isEmpty || effect.characters.length > maxRequirements) {
        throw const FormatException();
      }
      final messages = [
        ChatMessage.system(
          [
            '请为阅读器编写一条可重复使用的提示词。用户消息描述想要的效果，请把其中的重点、语言、语气、篇幅、格式和限制具体写入提示词。'
                '用户未指定提示词语言时，用${chinese ? "简体中文" : "英语"}撰写。'
                '只输出提示词正文，不执行任务，不加引言、代码围栏或解释，不编造书籍或用户数据。',
            '固定任务为${task._task}',
            if (task.slots.isEmpty)
              '任务无需变量，不要添加占位符或花括号。'
            else
              '下列变量必须原样各出现一次，不可添加其他变量。\n${task.slots.map((slot) => '{{$slot}}').join(' ')}',
          ].join('\n'),
        ),
        ChatMessage.humanText(effect),
      ];
      final output = await aiGenerateStream(
        messages,
        job: _job,
        grant: grant,
        runner: _runner,
      ).last.timeout(const Duration(seconds: 60));
      _job.require(grant);
      return normalize(task, output, chinese: chinese);
    } finally {
      cancel();
    }
  }

  void cancel() {
    _job.cancel();
    _runner.cancel();
  }

  /// Accept both placeholder spellings already used by the reader. Refuse
  /// invented fields because the template renderer cannot supply their values.
  static String normalize(AiPrompts task, String raw, {required bool chinese}) {
    final reply = splitReasoningEnvelope(raw).answerContent.trim();
    final fence = RegExp(
      r'^```(?:text|markdown|md)?\s*\n([\s\S]*?)\n?```$',
      caseSensitive: false,
    );
    final text = (fence.firstMatch(reply)?[1] ?? reply).trim();
    if (text.isEmpty || text.length > 4000 || text.contains('<think')) {
      throw const FormatException();
    }
    final missing = task.slots.toSet();
    final pattern = RegExp(r'\{\{(\w+)\}\}|\{(\w+)\}');
    if (text.replaceAll(pattern, '').contains(RegExp(r'[{}]'))) {
      throw const FormatException();
    }
    final instruction = text.replaceAllMapped(pattern, (match) {
      final slot = match[1] ?? match[2]!;
      if (!missing.remove(slot)) throw const FormatException();
      return '{{$slot}}';
    });
    final labels = {
      'language_locale': chinese ? '回复语言' : 'Reply language',
      'from_locale': chinese ? '源语言' : 'Source language',
      'to_locale': chinese ? '目标语言' : 'Target language',
      'previous_content': chinese ? '前文' : 'Previous passage',
      'contextText': chinese ? '参考上下文（无需翻译）' : 'Reference only',
      'text': chinese ? '待翻译文本' : 'Text to translate',
    };
    final result = [
      instruction,
      for (final slot in missing) '${labels[slot]}\n{{$slot}}',
      if (task == AiPrompts.mindmap &&
          ![
            'mindmap_draw',
            'title',
            'hierarchicalList',
          ].every(instruction.contains))
        chinese
            ? '请调用 mindmap_draw，用 title 提供标题，用 hierarchicalList 提供分层缩进的项目列表。'
            : 'Call mindmap_draw with a title and an indented bullet list in hierarchicalList.',
    ].join('\n\n');
    if (result.length > 4000) throw const FormatException();
    return result;
  }
}

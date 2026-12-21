import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/ai_prompts.dart';
import 'package:anx_reader/service/ai/model_gateway.dart';
import 'package:langchain_core/chat_models.dart';
import 'package:langchain_core/prompts.dart';

class PromptTemplatePayload {
  const PromptTemplatePayload({
    required this.template,
    required this.variables,
    required this.identifier,
    this.includesContext = false,
  });

  final ChatPromptTemplate template;
  final Map<String, dynamic> variables;
  final AiPrompts identifier;
  final bool includesContext;

  ReadingGrant get grant => switch (identifier) {
    AiPrompts.test => ReadingGrant.input,
    AiPrompts.translate =>
      includesContext ? ReadingGrant.context : ReadingGrant.selection,
    AiPrompts.fullTextTranslate => ReadingGrant.visible,
    AiPrompts.summaryThePreviousContent => ReadingGrant.context,
    AiPrompts.summaryTheChapter => ReadingGrant.chapter,
    AiPrompts.summaryTheBook || AiPrompts.mindmap => ReadingGrant.book,
    AiPrompts.readingAnalysis => ReadingGrant.statistics,
  };

  List<ChatMessage> buildMessages() {
    try {
      return template.formatPrompt(variables).toChatMessages();
    } catch (e) {
      Prefs().deleteAiPrompt(identifier);
      final prompt = Prefs().getAiPrompt(identifier);
      final normalized = _normalizePrompt(prompt);
      final template = ChatPromptTemplate.fromPromptMessages([
        HumanChatMessagePromptTemplate.fromTemplate(normalized),
      ]);
      return template.formatPrompt(variables).toChatMessages();
    }
  }

  String buildString() {
    return buildMessages().last.contentAsString;
  }
}

PromptTemplatePayload generatePromptTest() {
  final prompt = Prefs().getAiPrompt(AiPrompts.test);
  final normalized = _normalizePrompt(prompt);
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate(normalized),
  ]);
  final currentLocale = Prefs().locale?.languageCode ?? Platform.localeName;
  return PromptTemplatePayload(
    template: template,
    variables: {'language_locale': currentLocale},
    identifier: AiPrompts.test,
  );
}

PromptTemplatePayload generatePromptSummaryTheChapter() {
  final prompt = Prefs().getAiPrompt(AiPrompts.summaryTheChapter);
  final normalized = _normalizePrompt(prompt);
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate(normalized),
  ]);
  return PromptTemplatePayload(
    template: template,
    variables: {},
    identifier: AiPrompts.summaryTheChapter,
  );
}

PromptTemplatePayload generatePromptSummaryTheBook() {
  final prompt = Prefs().getAiPrompt(AiPrompts.summaryTheBook);
  final normalized = _normalizePrompt(prompt);
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate(normalized),
  ]);
  return PromptTemplatePayload(
    template: template,
    variables: {},
    identifier: AiPrompts.summaryTheBook,
  );
}

PromptTemplatePayload generatePromptMindmap() {
  final prompt = Prefs().getAiPrompt(AiPrompts.mindmap);
  final normalized = _normalizePrompt(prompt);
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate(normalized),
  ]);
  return PromptTemplatePayload(
    template: template,
    variables: {},
    identifier: AiPrompts.mindmap,
  );
}

PromptTemplatePayload generatePromptSummaryThePreviousContent(
  String previousContent,
) {
  final prompt = Prefs().getAiPrompt(AiPrompts.summaryThePreviousContent);
  final normalized = _normalizePrompt(prompt);
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate(normalized),
  ]);
  return PromptTemplatePayload(
    template: template,
    variables: {'previous_content': previousContent.trim()},
    identifier: AiPrompts.summaryThePreviousContent,
  );
}

PromptTemplatePayload generatePromptTranslate(
  String text,
  String toLocale,
  String fromLocale, {
  String? contextText,
}) {
  return _translationPrompt(
    AiPrompts.translate,
    text,
    toLocale,
    fromLocale,
    contextText: contextText,
  );
}

PromptTemplatePayload _translationPrompt(
  AiPrompts identifier,
  String text,
  String toLocale,
  String fromLocale, {
  String? contextText,
  String? instruction,
}) {
  final saved = (instruction ?? Prefs().getAiPrompt(identifier)).trim();
  final prompt = saved.isEmpty ? identifier.getPrompt() : saved;
  final values = {
    'text': text.trim(),
    'to_locale': toLocale,
    'from_locale': fromLocale,
    'contextText': (contextText ?? '').trim(),
  };
  // Expand only known variables, once. Literal braces in a custom prompt,
  // book text or JSON example must never be parsed as another template.
  const names = 'text|to_locale|from_locale|contextText';
  final slots = RegExp('{{($names)}}|{($names)}');
  final used = <String>{};
  final rendered = prompt.replaceAllMapped(slots, (match) {
    final name = match[1] ?? match[2]!;
    used.add(name);
    return values[name]!;
  });
  final request = [
    rendered,
    if (!used.contains('from_locale') && fromLocale != 'Auto')
      'Source language\n$fromLocale',
    if (!used.contains('to_locale')) 'Translate into $toLocale.',
    if (!used.contains('contextText') && values['contextText']!.isNotEmpty)
      'Reference passages\n${values['contextText']}',
    if (!used.contains('text')) 'Selected passage\n${values['text']}',
  ].join('\n\n');
  final template = ChatPromptTemplate.fromPromptMessages([
    HumanChatMessagePromptTemplate.fromTemplate('{request}'),
  ]);
  return PromptTemplatePayload(
    template: template,
    variables: {'request': request},
    identifier: identifier,
    includesContext: values['contextText']!.isNotEmpty,
  );
}

PromptTemplatePayload generatePromptFullTextTranslate(
  String text,
  String toLocale,
  String fromLocale, {
  String? contextText,
  String? instruction,
}) {
  return _translationPrompt(
    AiPrompts.fullTextTranslate,
    text,
    toLocale,
    fromLocale,
    contextText: contextText,
    instruction: instruction,
  );
}

String _normalizePrompt(String template) {
  return template.replaceAll('{{', '{').replaceAll('}}', '}');
}

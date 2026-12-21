import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/ai_quick_prompt_chip.dart';
import 'package:anx_reader/service/ai/prompt_generate.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';

/// A suggestion only drafts text. Its required tools are checked separately
/// from the model's approved tools. Choosing a task never grants access.
class ChatPrompt {
  const ChatPrompt(
    this.icon,
    this.label,
    this.prompt, {
    this.tools = const [],
    this.hint,
  });
  final IconData icon;
  final String label, prompt;
  final List<String> tools;
  final String? hint;
}

List<ChatPrompt> chatPrompts(
  L10n l, {
  required bool reading,
  required bool selection,
  required List<AiQuickPromptChip> extra,
}) {
  final zh = l.chinese;
  final plain = [
    ChatPrompt(
      Icons.lightbulb_outline_rounded,
      l.aiQuickPromptExplain,
      l.aiQuickPromptExplainText,
    ),
    ChatPrompt(
      Icons.short_text_rounded,
      l.aiQuickPromptSummary,
      l.aiQuickPromptSummaryText,
    ),
    ChatPrompt(
      Icons.manage_search_rounded,
      l.aiQuickPromptAnalyze,
      l.aiQuickPromptAnalyzeText,
    ),
    ChatPrompt(
      Icons.chat_bubble_outline_rounded,
      l.aiQuickPromptOpinion,
      l.aiQuickPromptOpinionText,
    ),
    ChatPrompt(
      Icons.tips_and_updates_outlined,
      l.aiQuickPromptSuggest,
      l.aiQuickPromptSuggestText,
    ),
  ];
  return [
    for (final chip in extra) ChatPrompt(chip.icon, chip.label, chip.prompt),
    if (selection)
      ...plain
    else if (reading) ...[
      ChatPrompt(
        Icons.subject_rounded,
        l.settingsAiPromptSummaryTheChapter,
        generatePromptSummaryTheChapter().buildString(),
        hint: zh ? '提炼当前章节的要点' : 'Key points from this chapter',
        tools: const ['current_chapter_content'],
      ),
      ChatPrompt(
        Icons.auto_stories_outlined,
        l.settingsAiPromptSummaryTheBook,
        generatePromptSummaryTheBook().buildString(),
        hint: zh ? '结合目录和相关章节梳理全书' : 'Use the contents and relevant chapters',
        tools: const ['current_book_toc', 'chapter_content_by_href'],
      ),
      ChatPrompt(
        Icons.account_tree_outlined,
        l.settingsAiPromptMindmap,
        generatePromptMindmap().buildString(),
        hint: zh ? '梳理本章概念与关系' : 'Map the ideas in this chapter',
        tools: const ['current_chapter_content', 'mindmap_draw'],
      ),
    ] else ...[
      ChatPrompt(
        Icons.history_rounded,
        zh ? '回顾阅读' : 'Reading recap',
        l.quickPrompt2,
        hint: l.quickPrompt2,
        tools: const ['reading_history'],
      ),
      ChatPrompt(
        Icons.edit_note_rounded,
        zh ? '查找笔记' : 'Find notes',
        zh
            ? '请查找我的笔记，按主题归类，并概括每一类的要点。'
            : 'Find my notes, group them by topic and summarize the key ideas.',
        hint: zh ? '按主题归类，提炼要点' : 'Group notes by topic and summarize them',
        tools: const ['notes_search'],
      ),
      ChatPrompt(
        Icons.bookmarks_outlined,
        zh ? '挑选下一本书' : 'Find a book',
        zh
            ? '请从我的书架里找出还没读过的书，推荐一本并说明理由。'
            : 'Recommend one unread book from my shelves and explain why.',
        hint: zh ? '从书架的未读书中推荐一本' : 'Choose from unread books on my shelves',
        tools: const ['bookshelf_lookup'],
      ),
      ChatPrompt(
        Icons.library_books_outlined,
        zh ? '整理书架' : 'Organize shelves',
        l.quickPrompt11,
        hint: zh ? '先看分类方案，确认后再应用' : 'Review a plan before applying it',
        tools: const ['bookshelf_lookup', 'bookshelf_organize'],
      ),
    ],
    for (final prompt in Prefs().userPrompts.where((item) => item.enabled))
      ChatPrompt(Icons.bookmark_outline_rounded, prompt.name, prompt.content),
    if (!selection) ...plain,
  ];
}

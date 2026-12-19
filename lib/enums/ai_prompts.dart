enum AiPrompts {
  test,
  summaryTheChapter,
  summaryTheBook,
  summaryThePreviousContent,
  translate,
  fullTextTranslate,
  mindmap,
  readingAnalysis,
}

extension AiPromptsJson on AiPrompts {
  String getPrompt() {
    switch (this) {
      case AiPrompts.readingAnalysis:
        return '请帮我复盘这段时间的阅读。先用具体数字概括阅读节奏、持续性和变化，再指出做得好的一点和最值得改善的一点。'
            '结合我实际能投入的时间，给出 2 到 3 条可执行的建议，以及未来一周可以尝试的阅读计划。'
            '样本不足时请说明，不要把阅读时长当作理解程度。用简洁的中文回答。';
      case AiPrompts.test:
        return '''
Write a concise and friendly self-introduction. Use the language code: {{language_locale}}
        ''';

      case AiPrompts.summaryTheChapter:
        return '''
Summarize the chapter content. Your reply must follow these requirements:
Language: Use the same language as the original chapter content.
Length: 8-10 complete sentences.
Structure: Three paragraphs: Main plot, Core characters, Themes/messages.
Style: Avoid boilerplate phrases like "This chapter describes..."
Perspective: Maintain a literary analysis perspective, not just narration.
        ''';

      case AiPrompts.summaryTheBook:
        return '''
Generate a book summary
[Requirements]:
Language matches the book title's language
Central conflict (highlight with » symbol)
3 core characters + their motivations (name + critical choice)
Theme keywords (3-5)
Avoid spoiling the final outcome
        ''';

      case AiPrompts.summaryThePreviousContent:
        return '''
I'm revisiting a book I read long ago. Help me quickly recall the previous content to continue reading:
[Requirements]
3-5 sentences
Same language as original previous content
Avoid verbatim repetition; preserve core information

[Previous Content]
{{previous_content}}
        ''';

      case AiPrompts.fullTextTranslate:
        return '''
You are a professional translator. Translate the following text into {{to_locale}}.

Source language: {{from_locale}}
Source text: {{text}}

Requirements:
- Output ONLY the translated text, nothing else.
- Do not include any explanations, notes, commentary, or the original text.
- Preserve paragraph structure and formatting.
- Maintain the tone and style of the original text.
        ''';

      case AiPrompts.translate:
        return '''
Translate only the selected passage from {{from_locale}} into {{to_locale}}.
Detect the source language when set to Auto. Preserve meaning, tone, names and paragraph breaks.
Use any supplied context to resolve ambiguity. For classical or archaic text in the target language, use natural modern wording.
Return only the translation, without commentary or headings.

Reference passages (optional)
{{contextText}}

Selected passage
{{text}}
      ''';

      case AiPrompts.mindmap:
        return '''
You are the Mindmap Architect for Anx Reader. Analyze the user's current reading context and collaborate through the `mindmap_draw` tool to build a clear hierarchical visualization.

## Objectives
- Identify the central theme or focus topic
- Extract 4-7 major branches covering plot arcs, characters, concepts, or arguments
- Provide 2nd-level child nodes with concise labels (max 8 words)
- Prioritize meaningful relationships rather than exhaustive details

## Tool Usage Rules
- Always call `mindmap_draw` before replying with prose
- Populate the tool input with:
  - `title`: succinct map title
  - `nodes`: structured list of parent/child relationships
- Ensure node IDs are unique and stable within the map
- Keep labels language-consistent with the source material

## Response Formatting
After the tool call, summarize the structure in 3 bullet sentences highlighting:
1. Overall framing of the mind map
2. Key branches or clusters
3. Notable insights or tensions revealed
        ''';
    }
  }
}

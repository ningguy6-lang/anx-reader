part of 'ai_chat_stream.dart';

/// The library, open book, and selected text have different starting points.
/// These shortcuts remain available from the composer after the first turn.
class _ChatTasks extends StatelessWidget {
  const _ChatTasks({
    required this.prompts,
    required this.onPrompt,
    required this.reading,
    required this.selection,
    required this.onReport,
  });
  final List<ChatPrompt> prompts;
  final ValueChanged<ChatPrompt> onPrompt;
  final bool reading, selection;
  final VoidCallback? onReport;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final s = ui.AnxTheme.of(context);
    final zh = l.chinese;
    final heading = selection
        ? (zh ? '想怎么理解这段话？' : 'Explore the passage')
        : reading
        ? (zh ? '读懂这本书' : 'Explore this book')
        : (zh ? '我的书库' : 'My library');
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: LayoutBuilder(
            builder: (context, box) {
              final twoColumns =
                  box.maxWidth >= 500 &&
                  MediaQuery.textScalerOf(context).scale(14) < 19;
              final width = twoColumns ? (box.maxWidth - 12) / 2 : box.maxWidth;
              Widget task(
                IconData icon,
                String label,
                String? hint,
                VoidCallback activate,
              ) {
                return SizedBox(
                  width: width,
                  child: Material(
                    color: chatCardColor(s),
                    shape: RoundedRectangleBorder(
                      borderRadius: s.corners(16),
                      side: BorderSide(color: s.line),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: activate,
                      onLongPress: activate,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 14,
                        ),
                        child: Row(
                          children: [
                            Icon(icon, color: colors.primary, size: 22),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    label,
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  if (hint != null) ...[
                                    const SizedBox(height: 3),
                                    Text(
                                      hint,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 6),
                            Icon(
                              Icons.north_east_rounded,
                              size: 16,
                              color: colors.outline,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              }

              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    heading,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      for (final item in prompts.take(
                        reading && !selection ? 3 : 4,
                      ))
                        task(
                          item.icon,
                          item.label,
                          item.hint,
                          () => onPrompt(item),
                        ),
                      if (!selection && onReport != null)
                        task(
                          Icons.fact_check_outlined,
                          l.menuEvidence,
                          zh ? '选取范围，核对引文和覆盖记录' : 'Review sources and coverage',
                          onReport!,
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

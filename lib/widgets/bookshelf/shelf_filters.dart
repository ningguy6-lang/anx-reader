import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/enums/sort_field.dart';
import 'package:anx_reader/enums/sort_order.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/tag.dart';
import 'package:anx_reader/providers/book_filters.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/tags.dart';
import 'package:anx_reader/widgets/common/tag_chip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

String statusLabel(L10n l, ReadingStatusFilter status) => switch (status) {
  ReadingStatusFilter.finished => l.bookshelfFilterFinished,
  ReadingStatusFilter.reading => l.bookshelfFilterReading,
  ReadingStatusFilter.notStarted => l.bookshelfFilterNotStarted,
  ReadingStatusFilter.none => l.books,
};

void clearShelfFilters(WidgetRef ref) {
  ref.read(readingStatusFilterProvider.notifier).clear();
  ref.read(tagSelectionProvider.notifier).clear();
}

class ShelfFilters extends ConsumerWidget {
  const ShelfFilters({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final current = ref.watch(readingStatusFilterProvider);
    final selection = ref.watch(tagSelectionProvider);
    final tags = ref.watch(tagListProvider);
    final style = Theme.of(context).textTheme.titleSmall;

    Future<void> edit(Tag tag) async {
      final notifier = ref.read(tagListProvider.notifier);
      await TagChip.showEditDialog(
        context: context,
        initialName: tag.name,
        initialColor: tag.color,
        onRename: (name) => notifier.updateTag(tag.id, newName: name),
        onColorChange: (color) => notifier.updateTag(tag.id, color: color),
        onDelete: () async {
          await notifier.deleteTag(tag.id);
          if (context.mounted && selection.contains(tag.id)) {
            ref.read(tagSelectionProvider.notifier).toggle(tag.id);
          }
        },
      );
      if (context.mounted) ref.invalidate(bookListProvider);
    }

    return AlertDialog(
      scrollable: true,
      title: Text(l.shelfFilters),
      content: SizedBox(
        width: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l.bookshelfProgress, style: style),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              children: [
                for (final status in ReadingStatusFilter.values)
                  if (status != ReadingStatusFilter.none)
                    FilterChip(
                      label: Text(statusLabel(l, status)),
                      selected: current == status,
                      onSelected: (_) => ref
                          .read(readingStatusFilterProvider.notifier)
                          .toggle(status),
                    ),
              ],
            ),
            if (tags.value?.isNotEmpty ?? false) ...[
              const SizedBox(height: 16),
              Text(l.tagsSectionTitle, style: style),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  TagChip(
                    label: l.noTagFilter,
                    selected: selection.contains(kNoTagFilterId),
                    color: Colors.grey,
                    onTap: () => ref
                        .read(tagSelectionProvider.notifier)
                        .toggle(kNoTagFilterId),
                  ),
                  for (final tag in tags.requireValue)
                    TagChip(
                      label: tag.name,
                      color: tag.color,
                      selected: selection.contains(tag.id),
                      onTap: () => ref
                          .read(tagSelectionProvider.notifier)
                          .toggle(tag.id),
                      onLongPress: () => edit(tag),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 16),
            Text(l.bookshelfSort, style: style),
            const SizedBox(height: 6),
            ListenableBuilder(
              listenable: Prefs(),
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final field in SortFieldEnum.values)
                        ChoiceChip(
                          label: Text(field.getL10n(context)),
                          selected: field == Prefs().sortField,
                          onSelected: (_) {
                            Prefs().sortField = field;
                            ref.invalidate(bookListProvider);
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SegmentedButton<SortOrderEnum>(
                    showSelectedIcon: false,
                    segments: [
                      for (final order in SortOrderEnum.values)
                        ButtonSegment(
                          value: order,
                          label: Text(order.getL10n(context)),
                          icon: Icon(
                            order == SortOrderEnum.ascending
                                ? Icons.arrow_upward
                                : Icons.arrow_downward,
                          ),
                        ),
                    ],
                    selected: {Prefs().sortOrder},
                    onSelectionChanged: (values) {
                      Prefs().sortOrder = values.single;
                      ref.invalidate(bookListProvider);
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => clearShelfFilters(ref),
          child: Text(l.commonReset),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonOk),
        ),
      ],
    );
  }
}

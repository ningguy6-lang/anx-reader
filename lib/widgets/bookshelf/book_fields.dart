import 'package:anx_reader/models/book.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:flutter/material.dart';

class BookFields extends StatelessWidget {
  const BookFields({
    super.key,
    required this.book,
    required this.cover,
    required this.editing,
    required this.enabled,
    required this.title,
    required this.author,
  });
  final Book book;
  final Widget cover;
  final bool editing, enabled;
  final TextEditingController title, author;
  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final p = book.readingPercentage.clamp(0.0, 1.0);
    final style = Theme.of(context).textTheme.headlineSmall
        ?.copyWith(fontWeight: FontWeight.bold);
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (editing) ...[
          TextField(
            controller: title,
            autofocus: true,
            enabled: enabled,
            maxLines: null,
            style: style,
            decoration: InputDecoration(
              labelText: l.bookshelfTitle,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: author,
            enabled: enabled,
            maxLines: null,
            decoration: InputDecoration(
              labelText: l.bookshelfAuthor,
              border: const OutlineInputBorder(),
            ),
          ),
        ] else ...[
          Text(book.title, style: style),
          if (book.author.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(book.author),
            ),
        ],
        if (book.filePath.toLowerCase().endsWith('.pdf'))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              l.pdfSelectionHint,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        const SizedBox(height: 20),
        LinearProgressIndicator(value: p),
        Text('${(p * 100).toStringAsFixed(0)}%'),
      ],
    );
    return Padding(
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth < 440 ||
              MediaQuery.textScalerOf(context).scale(16) > 22) {
            return Column(
              children: [cover, const SizedBox(height: 16), fields],
            );
          }
          return Row(
            children: [
              cover,
              const SizedBox(width: 24),
              Expanded(child: fields),
            ],
          );
        },
      ),
    );
  }
}

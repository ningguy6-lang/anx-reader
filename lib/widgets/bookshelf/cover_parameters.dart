import 'package:anx_reader/service/ai/cover_options.dart';
import 'package:anx_reader/service/book_cover.dart';
import 'package:flutter/material.dart';

class CoverParameters extends StatefulWidget {
  const CoverParameters({
    super.key,
    required this.initial,
    required this.defaultSize,
  });
  final CoverOptions initial;
  final String defaultSize;

  @override
  State<CoverParameters> createState() => _CoverParametersState();
}

class _CoverParametersState extends State<CoverParameters> {
  static const sizes = {
    'auto': '自动尺寸',
    '1024x1536': '竖版 · 1024 × 1536',
    '1024x1024': '方形 · 1024 × 1024',
    '1536x1024': '横版 · 1536 × 1024',
    '1664x2496': '竖版 · 1664 × 2496',
    'custom': '自定义尺寸',
  };
  late final _genre = TextEditingController(text: widget.initial.genre);
  late final _scene = TextEditingController(text: widget.initial.summary);
  late final _dimensions = TextEditingController(
    text: widget.initial.size ?? widget.defaultSize,
  );
  late String _size = sizes.containsKey(_dimensions.text)
      ? _dimensions.text
      : 'custom';
  late String _format = widget.initial.outputFormat ?? 'default';
  late String _quality = widget.initial.quality ?? 'default';
  late String _lettering = widget.initial.renderText?.toString() ?? 'default';
  late int _compression = widget.initial.outputCompression;
  late int _previews = widget.initial.partialImages;
  String? _error;
  final _errorKey = GlobalKey();

  @override
  void dispose() {
    _genre.dispose();
    _scene.dispose();
    _dimensions.dispose();
    super.dispose();
  }

  void _save() {
    final options = CoverOptions(
      genre: _genre.text.trim(),
      summary: _scene.text.trim(),
      renderText: bool.tryParse(_lettering),
      size: _size == 'custom'
          ? _dimensions.text
                .trim()
                .toLowerCase()
                .replaceAll('×', 'x')
                .replaceAll(' ', '')
          : _size,
      quality: _quality == 'default' ? null : _quality,
      outputFormat: _format == 'default' ? null : _format,
      outputCompression: _compression,
      partialImages: _previews,
    );
    try {
      options.fields(widget.defaultSize);
      Navigator.pop(context, options);
    } on CoverError catch (error) {
      setState(() => _error = error.message);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final target = _errorKey.currentContext;
        if (target != null) Scrollable.ensureVisible(target, alignment: .5);
      });
    }
  }

  Widget _choose(
    String title,
    String value,
    Map<String, String> choices,
    ValueChanged<String> update,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: DropdownButtonFormField<String>(
        key: ValueKey('cover-$title-$value'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: title,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        items: [
          for (final item in choices.entries)
            DropdownMenuItem(
              value: item.key,
              child: Text(item.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: (next) {
          if (next != null) setState(() => update(next));
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      scrollable: true,
      title: const Text('生成参数'),
      content: SizedBox(
        width: 420,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const ValueKey('cover-genre'),
              controller: _genre,
              maxLength: 120,
              decoration: const InputDecoration(
                labelText: '画面风格（选填）',
                hintText: '东方武侠水墨风',
                border: OutlineInputBorder(),
                isDense: true,
                counterText: '',
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('cover-scene'),
              controller: _scene,
              minLines: 2,
              maxLines: 4,
              maxLength: 2000,
              decoration: const InputDecoration(
                labelText: '场景描述（选填）',
                hintText: '风雪孤城，白衣剑客立于城头，远山苍茫',
                border: OutlineInputBorder(),
                isDense: true,
                counterText: '',
              ),
            ),
            _choose('封面文字', _lettering, const {
              'default': '跟随提示词',
              'true': '由 AI 绘制书名和作者',
              'false': '纯插画，不绘制文字',
            }, (v) => _lettering = v),
            const SizedBox(height: 18),
            const Divider(),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('图片输出', style: theme.textTheme.titleSmall),
                TextButton(
                  key: const ValueKey('cover-webp-preset'),
                  onPressed: () => setState(() {
                    _size = '1024x1536';
                    _format = 'webp';
                    _compression = 85;
                    _quality = 'default';
                    _error = null;
                  }),
                  child: const Text('套用竖版 WebP 85%'),
                ),
              ],
            ),
            _choose('图片尺寸', _size, sizes, (v) => _size = v),
            if (_size == 'custom')
              Padding(
                padding: const EdgeInsets.only(top: 14),
                child: TextField(
                  controller: _dimensions,
                  decoration: const InputDecoration(
                    labelText: '宽 × 高（像素）',
                    hintText: '1024x1536',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
            _choose('生成画质', _quality, const {
              'default': '服务默认',
              'low': '低',
              'medium': '中',
              'high': '高',
            }, (v) => _quality = v),
            _choose('输出格式', _format, const {
              'default': '服务默认',
              'png': 'PNG',
              'webp': 'WebP',
              'jpeg': 'JPEG',
            }, (v) => _format = v),
            if (_format == 'webp' || _format == 'jpeg') ...[
              const SizedBox(height: 14),
              Text('压缩质量  $_compression%'),
              Slider(
                value: _compression.toDouble(),
                min: 0,
                max: 100,
                divisions: 100,
                label: '$_compression%',
                onChanged: (v) => setState(() => _compression = v.round()),
              ),
            ],
            _choose('中途预览', '$_previews', const {
              '0': '关闭',
              '1': '最多 1 次',
              '2': '最多 2 次',
              '3': '最多 3 次',
            }, (v) => _previews = int.parse(v)),
            const SizedBox(height: 10),
            Text(
              '可选参数需要服务支持。中途预览可能额外计费。输出格式用于接收图片，书架仍保存为 PNG。',
              style: theme.textTheme.bodySmall,
            ),
            if (_error != null)
              Text(
                _error!,
                key: _errorKey,
                style: TextStyle(color: theme.colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, const CoverOptions()),
          child: const Text('恢复默认'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('应用参数')),
      ],
    );
  }
}

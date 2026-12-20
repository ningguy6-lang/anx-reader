import 'package:anx_reader/service/book_cover.dart';

/// Per-generation choices. The service receives just the visible prompt
/// and image API fields, never a book object or a second chat request.
class CoverOptions {
  const CoverOptions({
    this.genre = '',
    this.summary = '',
    this.renderText,
    this.size,
    this.quality,
    this.outputFormat,
    this.outputCompression = 85,
    this.partialImages = 0,
  });

  final String genre, summary;
  final bool? renderText;
  final String? size, quality, outputFormat;
  final int outputCompression, partialImages;

  bool get compressible => outputFormat == 'webp' || outputFormat == 'jpeg';
  bool get streaming => partialImages > 0;
  bool get advanced => quality != null || outputFormat != null || streaming;

  String get extraPrompt => [
    if (genre.trim().isNotEmpty) '画面风格：${genre.trim()}',
    if (summary.trim().isNotEmpty) '场景描述：${summary.trim()}',
    if (renderText == true) '请将提示词中给出的书名和作者原样排在封面上，文字清晰，留出安全边距。',
    if (renderText == false) '只生成插画，画面不要出现文字、字母、标志或水印。',
  ].join('\n');

  String compose(String prompt) =>
      [prompt.trim(), extraPrompt].where((s) => s.isNotEmpty).join('\n');

  String label(String defaultSize) => [
    (size ?? defaultSize) == 'auto'
        ? '自动尺寸'
        : (size ?? defaultSize).replaceAll('x', ' × '),
    if (quality != null)
      const {'low': '低画质', 'medium': '中画质', 'high': '高画质'}[quality],
    if (outputFormat != null) outputFormat!.toUpperCase(),
    if (compressible) '$outputCompression%',
    if (streaming) '预览 $partialImages 次',
  ].join(' · ');

  Map<String, Object> fields(String defaultSize) {
    final dimensions = size ?? defaultSize;
    if (dimensions != 'auto' &&
        !RegExp(r'^[1-9][0-9]{0,4}x[1-9][0-9]{0,4}$').hasMatch(dimensions)) {
      throw const CoverError('图片尺寸请按宽 × 高填写，例如 1024x1536。');
    }
    if (dimensions != 'auto') {
      final [width, height] = dimensions.split('x').map(int.parse).toList();
      if (width > 16384 || height > 16384 || width * height > 48000000) {
        throw const CoverError('图片尺寸超出封面读取上限，请选择较小的尺寸。');
      }
    }
    if (!const {null, 'webp', 'png', 'jpeg'}.contains(outputFormat) ||
        !const {null, 'low', 'medium', 'high'}.contains(quality) ||
        (compressible && (outputCompression < 0 || outputCompression > 100)) ||
        partialImages < 0 ||
        partialImages > 3) {
      throw const CoverError('请检查输出格式、画质、压缩质量和预览次数。');
    }
    return {
      'size': dimensions,
      if (quality != null) 'quality': quality!,
      if (outputFormat != null) 'output_format': outputFormat!,
      if (compressible) 'output_compression': outputCompression,
      if (streaming) ...{'stream': true, 'partial_images': partialImages},
    };
  }
}

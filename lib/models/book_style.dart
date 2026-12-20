import 'dart:convert';

class BookStyle {
  static const minFont = 0.8, minLine = 1.15, maxScale = 3.0;
  static double scale(num value, double min, double fallback) =>
      value.isFinite ? value.clamp(min, maxScale).toDouble() : fallback;
  double _fontSize = 1.4, _lineHeight = 1.8;
  double get fontSize => _fontSize;
  set fontSize(double value) => _fontSize = scale(value, minFont, 1.4);
  double get lineHeight => _lineHeight;
  set lineHeight(double value) => _lineHeight = scale(value, minLine, 1.8);
  String fontFamily;
  double fontWeight;
  double letterSpacing;
  double wordSpacing;
  double paragraphSpacing;
  double sideMargin;
  double topMargin;
  double bottomMargin;
  double indent;
  int maxColumnCount;
  double headingFontSize;
  double columnThreshold;

  BookStyle({
    double fontSize = 1.4,
    this.fontFamily = 'Arial',
    this.fontWeight = 400,
    double lineHeight = 1.8,
    this.letterSpacing = 0.0,
    this.wordSpacing = 0.0,
    this.paragraphSpacing = 1.0,
    this.sideMargin = 6.0,
    this.topMargin = 90.0,
    this.bottomMargin = 50.0,
    this.indent = 0,
    this.maxColumnCount = 0,
    this.headingFontSize = 1.0,
    this.columnThreshold = 720.0,
  }) {
    this.fontSize = fontSize;
    this.lineHeight = lineHeight;
  }

  BookStyle copyWith({
    double? fontSize,
    String? fontFamily,
    double? fontWeight,
    double? lineHeight,
    double? letterSpacing,
    double? wordSpacing,
    double? paragraphSpacing,
    double? sideMargin,
    double? topMargin,
    double? bottomMargin,
    double? indent,
    int? maxColumnCount,
    double? headingFontSize,
    double? columnThreshold,
  }) {
    return BookStyle(
      fontSize: fontSize ?? this.fontSize,
      fontFamily: fontFamily ?? this.fontFamily,
      fontWeight: fontWeight ?? this.fontWeight,
      lineHeight: lineHeight ?? this.lineHeight,
      letterSpacing: letterSpacing ?? this.letterSpacing,
      wordSpacing: wordSpacing ?? this.wordSpacing,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      sideMargin: sideMargin ?? this.sideMargin,
      topMargin: topMargin ?? this.topMargin,
      bottomMargin: bottomMargin ?? this.bottomMargin,
      indent: indent ?? this.indent,
      maxColumnCount: maxColumnCount ?? this.maxColumnCount,
      headingFontSize: headingFontSize ?? this.headingFontSize,
      columnThreshold: columnThreshold ?? this.columnThreshold,
    );
  }

  Map<String, Object> toMap() {
    return {
      'fontSize': fontSize,
      'fontFamily': fontFamily,
      'fontWeight': fontWeight,
      'lineHeight': lineHeight,
      'letterSpacing': letterSpacing,
      'wordSpacing': wordSpacing,
      'paragraphSpacing': paragraphSpacing,
      'sideMargin': sideMargin,
      'topMargin': topMargin,
      'bottomMargin': bottomMargin,
      'indent': indent,
      'maxColumnCount': maxColumnCount,
      'headingFontSize': headingFontSize,
      'columnThreshold': columnThreshold,
    };
  }

  String toJson() {
    return '''
    {
      "fontSize": $fontSize,
      "fontFamily": "$fontFamily",
      "fontWeight": $fontWeight,
      "lineHeight": $lineHeight,
      "letterSpacing": $letterSpacing,
      "wordSpacing": $wordSpacing,
      "paragraphSpacing": $paragraphSpacing,
      "sideMargin": $sideMargin,
      "topMargin": $topMargin,
      "bottomMargin": $bottomMargin,
      "indent": $indent,
      "maxColumnCount": $maxColumnCount,
      "headingFontSize": $headingFontSize,
      "columnThreshold": $columnThreshold
    }
    ''';
  }

  factory BookStyle.fromJson(String json) {
    Map<String, dynamic> data = jsonDecode(json);
    final fontsSize = double.tryParse(data['fontSize'].toString()) ?? 1.4;
    double paragraphSpacing = data['paragraphSpacing'] is String
        ? double.parse(data['paragraphSpacing'])
        : data['paragraphSpacing'];
    double fontWeight = data['fontWeight'] == null
        ? 400
        : data['fontWeight'] is String
        ? double.parse(data['fontWeight'])
        : data['fontWeight'];

    if (paragraphSpacing > 5 || paragraphSpacing < 0) {
      paragraphSpacing = 1.5;
    }

    return BookStyle(
      fontSize: fontsSize,
      fontFamily: data['fontFamily'],
      fontWeight: fontWeight,
      lineHeight: double.tryParse(data['lineHeight'].toString()) ?? 1.8,
      letterSpacing: data['letterSpacing'] is String
          ? double.parse(data['letterSpacing'])
          : data['letterSpacing'],
      wordSpacing: data['wordSpacing'] is String
          ? double.parse(data['wordSpacing'])
          : data['wordSpacing'],
      paragraphSpacing: paragraphSpacing,
      sideMargin: data['sideMargin'] is String
          ? double.parse(data['sideMargin'])
          : data['sideMargin'],
      topMargin: data['topMargin'] is String
          ? double.parse(data['topMargin'])
          : data['topMargin'],
      bottomMargin: data['bottomMargin'] is String
          ? double.parse(data['bottomMargin'])
          : data['bottomMargin'],
      indent: data['indent'] == null
          ? 0
          : data['indent'] is String
          ? double.parse(data['indent'])
          : data['indent'],
      maxColumnCount: data['maxColumnCount'] == null
          ? 0
          : data['maxColumnCount'] is String
          ? int.parse(data['maxColumnCount'])
          : data['maxColumnCount'],
      headingFontSize: data['headingFontSize'] == null
          ? 1.5
          : data['headingFontSize'] is String
          ? double.parse(data['headingFontSize'])
          : data['headingFontSize'],
      columnThreshold: data['columnThreshold'] == null
          ? 720.0
          : data['columnThreshold'] is String
          ? double.parse(data['columnThreshold'])
          : data['columnThreshold'],
    );
  }
}

enum AiReasoningEffort {
  auto('auto'),
  none('none'),
  enabled('enabled'),
  minimal('minimal'),
  low('low'),
  medium('medium'),
  high('high'),
  xhigh('xhigh'),
  max('max');

  const AiReasoningEffort(this.code);

  final String code;

  static AiReasoningEffort fromCode(String? code) {
    return AiReasoningEffort.values.firstWhere(
      (value) => value.code == code,
      orElse: () => AiReasoningEffort.auto,
    );
  }
}

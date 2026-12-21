import 'package:anx_reader/service/vault/key.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class VaultPasswordField extends StatefulWidget {
  const VaultPasswordField({
    super.key,
    required this.controller,
    this.match,
    this.enabled = true,
    this.onEdit,
    this.last = false,
    this.label = '加密密码',
    this.autofocus = false,
    this.onSubmit,
    this.showRules = true,
  });
  final TextEditingController controller;
  final TextEditingController? match;
  final bool enabled, last;
  final String label;
  final bool autofocus, showRules;
  final VoidCallback? onSubmit;
  final VoidCallback? onEdit;
  @override
  State<VaultPasswordField> createState() => _VaultPasswordFieldState();
}

class _VaultPasswordFieldState extends State<VaultPasswordField> {
  String? error;
  bool show = false;
  @override
  Widget build(BuildContext context) {
    final confirm = widget.match != null;
    final label = confirm ? '确认${widget.label}' : widget.label;
    return TextFormField(
      controller: widget.controller,
      autofocus: widget.autofocus,
      onFieldSubmitted: (_) {
        if (widget.enabled && (confirm || widget.last)) widget.onSubmit?.call();
      },
      enabled: widget.enabled,
      obscureText: !show,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      textInputAction: confirm || widget.last
          ? TextInputAction.done
          : TextInputAction.next,
      keyboardType: TextInputType.visiblePassword,
      inputFormatters: [
        TextInputFormatter.withFunction((oldValue, newValue) {
          final problem = passwordEditError(newValue.text);
          if (error != problem) setState(() => error = problem);
          widget.onEdit?.call();
          return problem == null ? newValue : oldValue;
        }),
      ],
      forceErrorText: error,
      maxLength: maxPasswordLength,
      maxLengthEnforcement: MaxLengthEnforcement.none,
      autovalidateMode: AutovalidateMode.onUserInteraction,
      validator: (input) {
        final value = input ?? '';
        if (!confirm) return passwordError(value);
        if (value.isEmpty) return '请再次输入${widget.label}';
        return value == widget.match!.text ? null : '两次输入的${widget.label}不一致';
      },
      decoration: InputDecoration(
        labelText: label,
        helperText: confirm || !widget.showRules
            ? null
            : '12 到 128 位，仅限英文字母、数字和英文半角符号，不含空格',
        helperMaxLines: 2,
        errorMaxLines: 2,
        border: const OutlineInputBorder(),
        suffixIcon: IconButton(
          tooltip: show ? '隐藏$label' : '显示$label',
          onPressed: widget.enabled ? () => setState(() => show = !show) : null,
          icon: Icon(
            show ? Icons.visibility_off_outlined : Icons.visibility_outlined,
          ),
        ),
      ),
    );
  }
}

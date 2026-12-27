import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/ai_cache_count.dart';
import 'package:anx_reader/widgets/ai/thinking.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'surface.dart';

class AiLimitSettings extends StatelessWidget {
  const AiLimitSettings({super.key, required this.rpm, required this.maximum});
  final int rpm, maximum;

  Future<void> _editRate(BuildContext context) async {
    final l = L10n.of(context);
    final form = GlobalKey<FormState>();
    var value = Prefs().aiRpm;
    final result = await showDialog<int>(
      context: context,
      builder: (dialog) {
        void save() {
          if (form.currentState!.validate()) {
            form.currentState!.save();
            Navigator.pop(dialog, value);
          }
        }

        return AlertDialog(
          scrollable: true,
          title: Text(l.settingsAiRpm),
          content: SizedBox(
            width: 360,
            child: Form(
              key: form,
              child: TextFormField(
                key: const ValueKey('ai-rpm-input'),
                initialValue: value.toString(),
                autofocus: true,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  border: const OutlineInputBorder(),
                  suffixText: 'RPM',
                  helperText: l.settingsAiRpmTip,
                  helperMaxLines: 4,
                ),
                validator: (v) => int.tryParse(v ?? '') == null
                    ? (l.chinese
                          ? '填写每分钟的次数，0 表示不限'
                          : 'Enter a number, or 0 for no limit.')
                    : null,
                onSaved: (v) => value = int.parse(v!),
                onFieldSubmitted: (_) => save(),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: Text(l.commonCancel),
            ),
            FilledButton(onPressed: save, child: Text(l.commonSave)),
          ],
        );
      },
    );
    if (result != null && context.mounted) Prefs().aiRpm = result;
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final zh = l.chinese;
    final prefs = Prefs();
    final reminderOff = prefs.readingAnalysisApprovedScope != null;
    return AiGroup(
      title: zh ? '请求与数据' : 'Requests and data',
      children: [
        AiRow(
          l.settingsAiRpm,
          icon: Icons.speed_rounded,
          key: const ValueKey('ai-rpm'),
          onTap: () => _editRate(context),
          description: rpm == 0
              ? (l.chinese ? '不限次数' : 'Unlimited')
              : (l.chinese ? '每分钟最多 $rpm 次' : '$rpm requests per minute'),
        ),
        AiRow(
          l.settingsAiCache,
          icon: Icons.storage_rounded,
          key: const ValueKey('ai-cache'),
          onTap: () => showDialog<void>(
            context: context,
            builder: (_) => const _CacheDialog(),
          ),
          description: l.chinese
              ? '最多保留 $maximum 条'
              : 'Keep up to $maximum entries',
        ),
        AiRow(
          zh ? '阅读统计分析发送提醒' : 'Reading analysis reminder',
          anchor: '阅读统计分析发送提醒',
          key: const ValueKey('ai-reminder'),
          icon: Icons.notifications_none_rounded,
          description: reminderOff
              ? (zh
                    ? '已对上次确认的模型和数据范围关闭'
                    : 'Off for the last approved recipient and data')
              : (zh
                    ? '发送前确认数据和接收方'
                    : 'Review data and recipient before sending'),
          trailing: reminderOff
              ? TextButton(
                  onPressed: () => prefs.setReadingAnalysisApprovedScope(null),
                  child: Text(zh ? '恢复提醒' : 'Restore'),
                )
              : null,
        ),
      ],
    );
  }
}

class _CacheDialog extends ConsumerStatefulWidget {
  const _CacheDialog();
  @override
  ConsumerState<_CacheDialog> createState() => _CacheDialogState();
}

class _CacheDialogState extends ConsumerState<_CacheDialog> {
  late int maximum = Prefs().maxAiCacheCount.clamp(0, 1000);
  bool clearing = false;

  Future<void> clear() async {
    final l = L10n.of(context);
    if (!await confirmAiChange(
          context,
          l.chinese
              ? '清空 AI 缓存？对话历史会保留。'
              : 'Clear the AI cache? Chat history will be kept.',
          l.settingsAiCacheClear,
        ) ||
        !mounted) {
      return;
    }
    setState(() => clearing = true);
    try {
      await ref.read(aiCacheCountProvider.notifier).clearCache();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(l.commonError)));
      }
    } finally {
      if (mounted) setState(() => clearing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final count = ref.watch(aiCacheCountProvider);
    return AlertDialog(
      scrollable: true,
      title: Text(l.settingsAiCache),
      content: SizedBox(
        width: 390,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.chinese ? '缓存上限 · $maximum 条' : 'Entry limit · $maximum'),
            Slider(
              key: const ValueKey('ai-cache-slider'),
              value: maximum.toDouble(),
              min: 0,
              max: 1000,
              divisions: 100,
              label: maximum.toString(),
              onChanged: (value) => setState(() => maximum = value.round()),
            ),
            const Divider(),
            count.when(
              data: (value) => Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(l.settingsAiCacheCurrentSize(value)),
                  TextButton(
                    onPressed: clearing || value == 0 ? null : clear,
                    child: Text(l.settingsAiCacheClear),
                  ),
                ],
              ),
              loading: () => const LinearProgressIndicator(),
              error: (_, __) => TextButton(
                onPressed: () => ref.invalidate(aiCacheCountProvider),
                child: Text(l.commonRetry),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.commonCancel),
        ),
        FilledButton(
          onPressed: () {
            Prefs().maxAiCacheCount = maximum;
            Navigator.pop(context);
          },
          child: Text(l.commonSave),
        ),
      ],
    );
  }
}

part of 'ai_chat_stream.dart';

/// Only the timeline listens to token updates. The composer keeps its draft,
/// focus and delivery preview while the assistant streams a response.
class _ChatMessages extends ConsumerWidget {
  const _ChatMessages({
    required this.controller,
    required this.streaming,
    required this.empty,
    required this.item,
  });
  final ScrollController controller;
  final bool streaming;
  final Widget Function() empty;
  final Widget Function(
    ChatMessage message,
    int index,
    bool streaming,
    ChatMessage? lastAssistant,
  )
  item;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(aiChatProvider)
      .when(
        data: (messages) {
          if (messages.isEmpty) return empty();
          final last = messages.whereType<AIChatMessage>().lastOrNull;
          return ListView.builder(
            controller: controller,
            itemCount: messages.length,
            itemBuilder: (_, index) => item(
              messages[index],
              index,
              streaming && index == messages.length - 1,
              last,
            ),
          );
        },
        loading: () => Skeletonizer.zone(child: Bone.multiText()),
        error: (_, _) => Center(child: Text(L10n.of(context).commonError)),
      );
}

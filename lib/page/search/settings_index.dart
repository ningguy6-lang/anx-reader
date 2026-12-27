import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/font_model.dart';
import 'package:anx_reader/page/iap_page.dart';
import 'package:anx_reader/page/settings_page/ai.dart' show advancedAiLabel;
import 'package:anx_reader/page/settings_page/ai/tools.dart'
    show toolApprovalsLabel;
import 'package:anx_reader/page/settings_page/ai_provider_list_page.dart';
import 'package:anx_reader/page/settings_page/ai_privacy.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/page/settings_page/developer/developer_options_page.dart';
import 'package:anx_reader/page/settings_page/reading_layout.dart';
import 'package:anx_reader/page/settings_page/search_engines.dart';
import 'package:anx_reader/page/settings_page/settings_area.dart';
import 'package:anx_reader/page/settings_page/subpage/chapter_split_rules_page.dart';
import 'package:anx_reader/page/settings_page/subpage/font_manager.dart';
import 'package:anx_reader/page/settings_page/subpage/log_page.dart';
import 'package:anx_reader/service/ai/tools/ai_tool_registry.dart';
import 'package:anx_reader/service/translate/index.dart';
import 'package:anx_reader/service/vault/account.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/utils/platform_utils.dart';
import 'package:anx_reader/widgets/reading_page/widgets/bgimg_selector.dart';
import 'package:anx_reader/widgets/settings/about.dart';
import 'package:anx_reader/widgets/settings/setting_focus.dart';
import 'package:flutter/material.dart';

/// Only build links from app-owned labels. Do not reflect on preferences,
/// widget values, account names, custom prompts or books to build this list.
class SettingLink {
  SettingLink(
    this.area,
    this.title,
    this.keywords, {
    this.anchor,
    this.page,
    this.hint,
    this.isArea = false,
  });

  final SettingsArea? area;
  final String title, keywords;
  final String? anchor, hint;
  final Widget? page;
  final bool isArea;

  String path(L10n l) =>
      area == null || isArea ? title : '${area!.title(l)} › $title';

  Future<void> open(BuildContext context) async {
    FocusScope.of(context).unfocus();
    if (area == null && page == null) return openAboutDialog();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (context) {
          final target =
              page ??
              Scaffold(
                appBar: AppBar(title: Text(area!.title(L10n.of(context)))),
                body: SafeArea(child: area!.page),
              );
          if (isArea || area == null) return target;
          return SettingFocus(label: anchor ?? title, child: target);
        },
      ),
    );
  }

  late final _name = _clean(title);
  late final _words = keywords
      .split(' ')
      .map(_clean)
      .where((s) => s.isNotEmpty)
      .toSet();

  static final _separators = RegExp(r'[\s\-_.·/、，,。：:！？!?（）()]+');
  static String _clean(String text) =>
      text.toLowerCase().replaceAll(_separators, '');

  static List<SettingLink> search(
    List<SettingLink> links,
    String query,
    L10n l,
  ) {
    final term = _clean(query);
    if (term.isEmpty ||
        term == _clean(l.navBarSettings) ||
        term == 'settings') {
      return links.where((link) => link.isArea).toList();
    }
    final tokens = query
        .toLowerCase()
        .split(_separators)
        .where((s) => s.isNotEmpty)
        .toList();
    final simple = term.replaceAll(
      RegExp(
        r'^(请问|我想|我要|怎样|如何|怎么|哪里|能不能|打开|关闭|开启|关掉|设置|切换|更换|修改|调整|更改|调大|调小|把)+|(在哪里|在哪|怎么调|怎么改|怎么开|怎么关|一下|设置|功能|模式|大小|选项)$',
      ),
      '',
    );
    int rank(SettingLink link) {
      final name = link._name;
      if (name == term) return 100;
      if (link._words.contains(term)) return 95;
      if (name.contains(term)) return 85;
      if (link._words.any((word) => word.contains(term))) return 75;
      if (simple != term && simple.length >= 2) {
        if (name == simple || link._words.contains(simple)) return 70;
        if (name.contains(simple) ||
            link._words.any((s) => s.contains(simple))) {
          return 60;
        }
      }
      final group = link.area?.title(l).toLowerCase() ?? '';
      if (!link.isArea && _clean(group) == term) return 50;
      if (tokens.length > 1 &&
          tokens.every(
            (token) =>
                group.contains(token) ||
                name.contains(token) ||
                link._words.any((word) => word.contains(token)),
          )) {
        return 45;
      }
      if (term.length > 2 && _clean(link.path(l)).contains(term)) return 40;
      return 0;
    }

    final ranked = <(int, int)>[];
    for (final (i, link) in links.indexed) {
      final score = rank(link);
      if (score > 0) ranked.add((score, i));
    }
    ranked.sort(
      (a, b) => a.$1 == b.$1 ? a.$2.compareTo(b.$2) : b.$1.compareTo(a.$1),
    );
    return [for (final item in ranked) links[item.$2]];
  }
}

List<SettingLink> settingsIndex(BuildContext context) {
  final l = L10n.of(context);
  final links = <SettingLink>[];
  for (final area in SettingsArea.available) {
    void add(
      String title,
      String aliases, {
      String? anchor,
      Widget? page,
      String? hint,
    }) {
      links.add(
        SettingLink(
          area,
          title,
          aliases,
          anchor: anchor,
          page: page,
          hint: hint,
        ),
      );
    }

    links.add(SettingLink(area, area.title(l), area.name, isArea: true));
    switch (area) {
      case SettingsArea.appearance:
        add(
          l.settingsAppearanceTheme,
          '${l.settingsDarkMode} ${l.settingsLightMode} ${l.settingsSystemMode} 夜间 夜间模式 黑夜 黑色 暗色 暗黑 深色模式 白天 日间 浅色 跟随系统 护眼 dark light darkmode lightmode systemtheme theme night nightmode',
        );
        add(l.settingsAppearanceThemeColor, '强调色 主色 换颜色 配色 color');
        add('OLED Dark Mode', '纯黑 黑底 oled 真黑');
        add(l.componentHighMaterial, '玻璃 透明 材质 Liquid Glass Soft Glass');
        add(l.componentMotion, '动效 减少动态效果 motion');
        add(l.componentRadius, '圆角 弧度 corners radius');
        add(l.componentIconStrokeWidth, '图标线宽 图标粗细 图标 线宽 粗细 icons stroke');
        add(l.eInkMode, '电纸书 墨水屏 电子纸 eink 水墨');
        add(
          '应用界面字体',
          '字体管理 自定义字体 菜单字体 系统字体 全局界面 导入字体 app font ttf otf',
          page: const FontManagerPage(initialScope: FontScope.app),
        );
        add(
          l.settingsAppearanceLanguage,
          '语言切换 界面语言 中文 英文 英语 汉语 language locale',
        );
        add(l.settingsAppearanceOpenBookAnimation, '开书动画 打开特效 animation');
        add(l.settingsAdvancedAutoHideBottomBar, '隐藏底栏 自动隐藏 导航栏');
        add(l.reduceVibrationFeedback, '震动 振动 触觉反馈 haptic vibration');
        add(l.readingPageShowActionLabels, '按钮文字 工具栏文字 图标标签');
        add(l.settingsBookshelfCoverWidth, '书架封面 封面大小 缩略图 宽度 每行 列数 cover size');
        add(l.settingsBookshelfDefaultCoverShowTitle, '默认封面 书名 标题');
        add(l.settingsBookshelfDefaultCoverShowAuthor, '默认封面 作者');
        for (final item in [
          if (EnvVar.enableAIFeature) l.navBarAI,
          l.navBarStatistics,
          l.navBarNotes,
        ]) {
          add(
            '${l.settingsAppearanceBottomNavigatorShow} · $item',
            '底栏 导航栏 入口 标签页 隐藏$item 显示$item',
            anchor: item,
          );
        }
      case SettingsArea.reading:
        const layout = ReadingLayoutPage();
        add(
          '全局阅读字体',
          '字体管理 字体 导入字体 自定义字体 修改字体 书籍字体 正文字体 字型 字库 字体包 font ttf otf',
          page: const FontManagerPage(),
        );
        add(
          '单本阅读字体',
          '字体管理 本书字体 某本书 特定书籍 单独字体 一本书 字体覆盖',
          page: const FontManagerPage(initialScope: FontScope.book),
        );
        add(
          l.readingPageFontSize,
          '正文字号 字体大小 文字大小 字太小 字太大 字大 字小 放大 缩小 放大文字 字号大小 font size fontsize',
          page: layout,
        );
        add(l.readingPageLineSpacing, '行距 行高 行间距 line height', page: layout);
        add(
          l.readingPageParagraphSpacing,
          '段距 段落间距 段间距 paragraph',
          page: layout,
          anchor: l.readingPageLineSpacing,
        );
        add(
          l.pageTurningStyle,
          '${l.readingPagePageTurningMethod} ${l.horizontalScroll} ${l.scroll} ${l.slide} ${l.noAnimation} 翻页动画 左右翻页 上下翻页 横向滚动 横向翻页 从右往左 古籍 连续滚动 滚动翻页 scroll',
          page: layout,
        );
        add(
          '阅读主题配色',
          '纸张颜色 背景颜色 文字颜色 字体颜色 阅读背景 护眼 主题 theme',
          page: layout,
          anchor: l.settingsAppearanceTheme,
        );
        add(
          l.readingPageStyleBackground,
          '壁纸 背景图片 透明度 模糊 导入背景 夜间背景 background',
          page: Scaffold(
            appBar: AppBar(title: Text(l.readingPageStyleBackground)),
            body: const SingleChildScrollView(child: BgimgSelector()),
          ),
        );
        add(l.readingPageWritingDirection, '竖排 横排 纵向 竖版 古籍 书写方向 从右往左 vertical');
        add(
          l.readAlong,
          '双语对照 边读边翻 边看边翻译 预翻译 后几页 提前翻译 长上下文 原文对照 双语 translate',
          hint: '打开书后，在阅读设置中启用',
        );
        add(l.readingPageColumnCount, '列数 分栏 双页 单页 单栏 双栏 两栏 columns');
        add(l.readingPageColumnThreshold, '分栏宽度 自动分栏 列切换');
        add(l.readingPageConvertChinese, '繁体 简体 简繁转换 繁简转换 简体中文 繁体中文 简转繁 繁转简');
        add(l.codeHighlightTheme, '代码高亮 代码主题 code highlight');
        add(l.readingPageHeaderSettings, '页眉 顶部 进度 电量 时间 章节 标题 阅读信息 header');
        add(l.readingPageFooterSettings, '页脚 底部 进度 电量 时间 页码 阅读信息 footer');
        add(
          l.readingTypography,
          '${l.typographyChinese} ${l.typographyOriginal} ${l.useBookStyles} 中文排版 原书样式 原版排版 原始格式 出版社样式 自带样式 原书排版 宋体 注号',
          page: layout,
        );
        add(l.readingPageIndent, '首行缩进 段首 空两格 indent');
        add(
          l.readingPageSideMargin,
          '${l.readingPageVerticleMargin} 左右边距 页边距 左边距 右边距 留白 margin',
        );
        add(
          '${l.readingPageTopMargin} · ${l.readingPageBottomMargin}',
          '上下边距 页边距 留白 margin',
          anchor: l.readingPageTopMargin,
        );
        add(l.readingPageLetterSpacing, '字间距 字距 letter spacing');
        add(l.readingPageFontWeight, '字体粗细 加粗 粗体 字重 bold');
        add(l.headingFontSize, '标题字号 标题大小');
        add(l.textAlignment, '居中 两端对齐 左对齐 右对齐 文本对齐');
        add(l.customCssEnabled, '样式表 自定义样式 css 排版');
        add(l.readingPageFullScreen, '全屏 沉浸式 状态栏 fullscreen');
        if (AnxPlatform.isAndroid) {
          add(l.readingPageVolumeKeyTurnPage, '音量键翻页 音量按键');
        }
        add(l.readingPageSwapPageTurnArea, '交换翻页区域 左右对调 反向翻页');
        add(l.readingPageShowMenuOnHover, '鼠标悬停 悬浮菜单 hover');
        if (AnxPlatform.isDesktop) {
          add(
            l.readingPageKeyboardShortcutTurnPage,
            '键盘快捷键 键盘翻页 方向键 空格键 keyboard',
          );
        }
        add(l.readingPageAutoAdjustReadingTheme, '日夜切换 阅读夜间模式 自动深色');
        add(
          l.readingPageAutoMarkSelection,
          '自动划线 自动标注 选中高亮 自动高亮 自动标记 划线 批注 highlight',
        );
        add(
          l.readingPageAutoSummaryPreviousContent,
          '前情提要 自动总结 上次阅读 回顾 触发间隔 摘要 summary',
        );
        add(
          l.readingPageScreenTimeout,
          '屏幕常亮 不息屏 不锁屏 保持唤醒 息屏时间 屏幕不灭 休眠 亮屏 timeout',
        );
        add(
          l.readingPagePageTurningMethod,
          '翻页区域 点击翻页 点击区域 自定义翻页 点按 手势 ${l.customPageTurnConfig}',
        );
      case SettingsArea.sync:
        add('本地导入', '本地备份 导入导出 还原书库 ZIP 合并 恢复 离线迁移 覆盖 import');
        add('本地导出', '本地备份 导入导出 备份书库 ZIP 加密备份 离线迁移 export');
        add(
          '导入原版 Anx Reader 云端数据',
          '原项目 旧版 旧书库 云备份 迁移 兼容 WebDAV 坚果云 书籍 批注 笔记 进度',
        );
        add(
          '本地自动备份',
          '定时备份 备份时间 数据变动 翻页 立即备份 5分钟 间隔 频率 启动 打开书籍 结束阅读 本地版本 找回 恢复',
        );
        add('云端同步时机', '自动同步 备份时间 定时同步 数据变动 进度 翻页 5分钟 延迟 间隔 频率 启动 前台 打开书籍 结束阅读');
        add('云端版本历史', '自动备份 历史版本 误删 恢复书籍 找回笔记 按时间 按次数 保留策略');
        add(
          '加密同步 · 云存储服务',
          '${VaultBackend.values.map((b) => b.label).join(" ")} 网盘 云盘 云同步 保险库 坚果云 对象存储 存储桶 云备份 同步地址 用户名 更换存储或凭据 endpoint bucket 密码 S3兼容 路径样式 PathStyle SessionToken 临时凭据 SAS 容器 目录前缀 AccessKey SecretAccessKey 区域 Region WebDAV密码 WebDAV地址',
          anchor: '云存储服务',
          hint: 'WebDAV、S3、Azure',
        );
        add('书库主密码', '加密密码 书库密码 保险库密码 秘钥 密钥 统一密码 解锁 主密钥');
        add('本地书库加密', '本机加密 原书 封面 数据库 解密 离线保护 文件加密 SQLCipher');
        add('在此设备上记住密码', '保存密钥 记住密码 自动解锁 钥匙串 keychain');
        add('自动同步', '自动备份 多设备同步 后台同步 auto');
        add('立即同步', '手动同步 刷新书架 同步书架');
        add('锁定并清除本机保存的密钥', '清除密钥 退出同步 忘记密码 锁定保险库');
        add('删除本地文件前询问是否核验云端副本', '仅删除本地 删本地 释放空间 保留云端 删除核验 云端校验 删除提醒 重新核验');
      case SettingsArea.conversion:
        add('转换服务', '文档转换 PDF转EPUB 格式转换 重排版 扫描件 文字识别 OCR Datalab Marker');
        add('转换接口地址', 'PDF 服务地址 自定义地址 endpoint', anchor: '接口地址');
        add('转换 API Key', '转换密钥 Datalab token Marker');
        add('上传前再次提醒', '上传提醒 转换提醒 PDF上传 授权 重新提示');
      case SettingsArea.narrate:
        add(l.ttsRoles, '听书 多角色 对话 配音 旁白 分角色朗读 多人朗读 TTS character voices');
        add(l.ttsAutoNextChapter, '听书 连播 自动续播 朗读 下一节 小节 自动下一章 autoplay');
        add(l.allowMixing, '混音 一起播放 音频共存 背景音乐');
        add(
          l.ttsType,
          '朗读服务 ${l.settingsNarrateTtsService} 听书 语音合成 朗读引擎 系统TTS 在线TTS 配置密钥 阿里云 微软 Azure OpenAI 豆包 Doubao MiniMax ElevenLabs',
        );
        add(
          l.settingsNarrateTtsVoiceModels,
          '音色 朗读声音 发音人 声音模型 语音模型 换声音 试听 听书 获取语音 语速 音调 TTS',
        );
      case SettingsArea.translate:
        add(
          l.underlineTranslation,
          '划词翻译 选中翻译 翻译引擎 翻译服务 语言 目标语言 译文 原文 翻译成中文 AI翻译 ${l.selectionAiTranslate} ${l.selectionDefaultContext} 上下文',
        );
        add(l.readingPageAutoTranslateSelection, '自动翻译 选词即翻 划线翻译 翻译弹窗');
        add(l.fullTextTranslation, '全文翻译 整本翻译 整章翻译 双语 目标语言 译文 原文');
        add(
          l.translationServiceConfiguration,
          '翻译密钥 接口 词典 ${TranslateService.activeValues.map((s) => s.getLabel(context)).join(" ")}',
        );
      case SettingsArea.privacy:
        add(
          l.privacyShortcut(AiPrivacyPreset.selection),
          'AI隐私 仅选文 仅选中文本 只发选文 划词翻译 划词提问 selection only',
        );
        for (final data in AiData.library) {
          add(
            l.bookListLabel(data),
            'AI隐私 ${l.dataLabel(data)} 适用图书 图书范围 白名单 黑名单 allowlist blocklist',
          );
        }
        for (final use in AiExtra.values.where(
          (e) => AiData.library.contains(e.data),
        )) {
          add(
            l.extraLabel(use),
            'AI隐私 扩展权限 扩展用途 ${l.dataLabel(use.data)} privacy',
          );
        }
        add(
          l.dataLabel(AiData.promptTemplate),
          '生成提示词 AI生成提示词 提示词权限 generate prompt',
        );
        add(
          l.dataLabel(AiData.bookText),
          'AI隐私 权限 原书 正文 选文 翻译 摘要 隐私设置 图书名单 黑名单 白名单 细分权限 privacy text allowlist blocklist',
        );
        add(
          l.dataLabel(AiData.notes),
          'AI隐私 隐私分级 权限 笔记 划线 批注 黑名单 白名单 细分权限 privacy notes allowlist blocklist',
        );
        add(
          l.dataLabel(AiData.readingInfo),
          'AI隐私 权限 阅读记录 阅读历史 阅读时长 进度 书架信息 黑名单 白名单 细分权限 privacy history allowlist blocklist',
        );
      case SettingsArea.ai:
        const providers = AiProviderListPage();
        add(l.aiDefaultImageModel, '封面绘图 生图模型 图片生成 文生图 AI封面 image model');
        add(
          l.settingsAiProviders,
          'AI服务 AI供应商 配置模型 默认模型 切换模型 聊天模型 添加供应商 大模型 模型列表 自定义接口 请求地址 url API key apikey 密钥 秘钥 轮换 连接测试 DeepSeek OpenAI Claude Gemini GPT 豆包 智谱 Zhipu GLM ${l.settingsAiServices}',
          page: providers,
        );
        final zh = l.localeName.startsWith('zh');
        add(
          zh ? '默认对话模型' : 'Default chat model',
          '默认模型 默认服务 切换模型 选择AI 选择供应商 对话模型 获取模型 拉取模型 模型名称 模型列表 模型ID chat model',
          anchor: l.settingsAiProviderModel,
        );
        add(
          '${l.settingsAi} · ${l.settingsAiProviderSetDefault}',
          '默认模型 默认服务 切换模型 选择AI',
          page: providers,
        );
        add(
          'AI ${advancedAiLabel(l)}',
          'AI高级设置 接口 参数 限流 缓存 advanced settings',
          anchor: advancedAiLabel(l),
        );
        for (final (name, aliases) in [
          (l.settingsAiProviderUrl, '自定义地址 完整请求地址 代理地址 接口URL baseurl endpoint'),
          (
            l.settingsAiProviderApiKeys,
            'API密钥 apikey APIkey轮换 添加密钥 多密钥 令牌 token',
          ),
          (l.settingsAiProviderTestConnection, '测试连通性 测试模型 测试连接'),
          (
            l.settingsAiProviderProtocol,
            '接口类型 协议类型 Completions Responses Messages 自定义OpenAI 自定义Claude 自定义接口 兼容协议 自定义供应商 Anthropic',
          ),
        ]) {
          add('${l.settingsAi} · $name', '$name $aliases', anchor: name);
        }
        add(
          l.aiWebSearch,
          '联网搜索 网页搜索 联网问答 网络检索 web search',
          page: providers,
          hint: '选择供应商后配置',
        );
        add(l.settingsAiProviderReasoningEffort, '思考强度 思考 深度思考 推理强度 reasoning');
        add(l.settingsAiRpm, '每分钟 请求次数 速率限制 限流 频率 rpm');
        add('阅读统计分析发送提醒', 'AI分析 授权 数据提醒 恢复提醒 阅读报告');
        add(
          l.settingsAiChatDisplay,
          '聊天窗口 分屏 浮窗 弹出 侧栏 面板方向 ${l.settingsAiPanelPosition} ${l.settingsAiChatDisplayMode}',
        );
        add(l.settingsAiPrompt, '系统提示词 内置提示词 AI指令 prompt');
        for (final name in [
          l.settingsAiPromptTest,
          l.settingsAiPromptSummaryTheChapter,
          l.settingsAiPromptSummaryTheBook,
          l.settingsAiPromptSummaryThePreviousContent,
          l.selectionPrompt,
          l.settingsAiPromptFullTextTranslate,
          l.settingsAiPromptMindmap,
          '阅读统计分析',
        ]) {
          add(
            '$name · ${l.settingsAiPrompt}',
            '$name 提示词 prompt',
            anchor: name,
          );
        }
        add(
          l.settingsAiUserPrompts,
          '我的提示词 自定义提示词 快捷提示词 我的指令 用户提示词 快捷提问 prompts',
        );
        add(toolApprovalsLabel(l), 'AI工具 默认批准 撤销授权 取消批准 工具与授权 tool approvals');
        add(
          l.settingsAiTools,
          '工具调用 智能体 工具权限 工具授权 默认批准 撤销授权 agent tools approvals',
        );
        for (final tool in AiToolRegistry.definitions) {
          add(tool.displayName(l), 'AI工具 ${tool.id}');
        }
        add(l.settingsAiCache, '清除AI缓存 ${l.settingsAiCacheClear} 占用空间 聊天缓存');
      case SettingsArea.voice:
        add(
          '语音识别',
          '语音输入 听写 语音转文字 录完转文字 边说边转文字 实时转写 麦克风 语音助手 语音设置 豆包 DeepSeek ASR 语音转写 流式语音',
        );
        add(
          '录完转文字 · 边说边转文字',
          '语音转文字 流式转写 录音转写 豆包实时识别 标准版 2.0 录音直传 Base64 极速版 麦克风 说话转文字',
          anchor: '转写方式',
          hint: '选择豆包后切换',
        );
        add('语音 API Key', '语音密钥 识别密钥 豆包key deepseek语音 清除语音密钥');
        add('显示悬浮麦克风', '悬浮球 浮动按钮 麦克风图标 隐藏麦克风 全局语音助手 话筒 mic');
        if (AnxPlatform.isDesktop) {
          add(
            '呼出语音助手',
            '快捷键 语音快捷键 自定义快捷键 快捷方式 快捷键冲突 热键 唤起语音助手 shortcut hotkey',
          );
        }
        add('已有音频转写', '录音文件识别 音频链接 本机音频 转写文件 音频文件 豆包');
      case SettingsArea.storage:
        add(l.storageInfo, '空间占用 存储空间 磁盘占用 总大小 ${l.storageTotalSize}');
        add(l.storageTotalSize, '占用空间 总容量');
        add(l.storageDatabaseFile, '数据库大小 db');
        add(l.storageDataFile, '数据文件大小');
        add(l.storageBookFile, '原书文件大小 电子书空间');
        add(l.storageCoverFile, '封面空间');
        add(l.storageFontFile, '字体空间');
        add(l.storageLogFile, '日志大小 log');
        add(
          l.storageClearCache,
          '缓存文件 清理缓存 删除缓存 释放空间 cache',
          anchor: l.storageCacheFile,
        );
        add(
          l.storageDataFileDetails,
          '存储文件详情 数据文件 ${l.storageBookFile} ${l.storageCoverFile} ${l.storageFontFile} 文件位置',
        );
        if (AnxPlatform.isWindows) {
          add(l.storageCustomLocation, '更改路径 存储路径 书库位置 迁移目录');
        }
      case SettingsArea.advanced:
        add(
          l.chapterSplitting,
          '章节拆分 分章 章节规则 正则表达式 txt',
          page: const ChapterSplitRulesPage(),
        );
        add(l.settingsAdvancedClearLogWhenStart, '启动清除日志 自动清理日志');
        add(
          l.settingsAdvancedLog,
          '查看日志 导出日志 删除日志 日志文件 log',
          page: const LogPage(),
        );
        add(
          l.md5Management,
          '重复书籍 重复文件 去重 查重 校验 计算MD5 ${l.md5CalculateMissing} ${l.duplicateFile}',
        );
        add(l.settingsAdvancedEnableJavascriptForEpub, '脚本 JS javascript epub');
        add(l.settingsAdvancedHttpProxyEnabled, '网络代理 网络设置 代理开关 http proxy');
        add(l.settingsAdvancedTrustUserCertificates, '证书 信任证书 自签名 https TLS');
        add(l.settingsAdvancedHttpProxyConfig, '代理地址 代理端口 主机 测试网络 http proxy');
        add(
          l.searchManageEngines,
          '搜索引擎 默认搜索 搜索显示模式 外部浏览器 弹窗 搜索网址 ${l.searchDefaultEngine} ${l.searchDisplayMode}',
          page: const SearchEnginesSetting(),
        );
        add(l.showAllHintsAgain, '恢复所有提示 提醒 重置提示 不再提示 新手提示');
        add(l.viewChangelog, '更新日志 更新记录 版本记录 changelog');
        add(l.viewOnboarding, '欢迎页 引导 新手教程 onboarding');
    }
  }
  links.add(
    SettingLink(
      null,
      l.appAbout,
      '关于 版本 反馈 GitHub 仓库 软件信息 about',
      isArea: true,
    ),
  );
  if (Prefs().developerOptionsEnabled) {
    links.add(
      SettingLink(
        null,
        'Developer Options',
        '开发者选项 振动测试 调试',
        page: const DeveloperOptionsPage(),
        isArea: true,
      ),
    );
  }
  if (EnvVar.enableInAppPurchase) {
    links.add(
      SettingLink(
        null,
        l.iapPageTitle,
        '内购 订阅 购买',
        page: const IAPPage(),
        isArea: true,
      ),
    );
  }
  return List.unmodifiable(links);
}

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Minimal zero-codegen localization bundle supporting English (`en`) and
/// Simplified Chinese (`zh`) for the demo application.
final class TodoStrings {
  const TodoStrings._(this.isZh);

  final bool isZh;

  static const LocalizationsDelegate<TodoStrings> delegate =
      _TodoStringsDelegate();

  static const List<Locale> supportedLocales = <Locale>[
    Locale('en'),
    Locale('zh'),
  ];

  static TodoStrings of(BuildContext context) {
    final instance = Localizations.of<TodoStrings>(context, TodoStrings);
    if (instance != null) {
      return instance;
    }
    final locale = Localizations.maybeLocaleOf(context);
    return TodoStrings._(locale?.languageCode == 'zh');
  }

  String get appBrand => isZh ? 'SUPER COCKPIT' : 'SUPER COCKPIT';
  String get inboxTitle => isZh ? '收件箱' : 'Inbox';
  String get todayTitle => isZh ? '今天' : 'Today';
  String get completedTitle => isZh ? '已完成' : 'Completed';
  String get newTask => isZh ? '新建任务' : 'New task';
  String get settingsTitle => isZh ? '设置' : 'Settings';
  String get taskDetailTitle => isZh ? '任务详情' : 'Task detail';
  String get overviewTab => isZh ? '概览' : 'Overview';
  String get historyTab => isZh ? '历史' : 'History';
  String get readOnlyBadge => isZh ? '只读' : 'Read-only';
  String get inboxEyebrow => isZh ? '收件箱' : 'Inbox';
  String get todayEyebrow => isZh ? '今天' : 'Today';
  String get completedEyebrow => isZh ? '已完成' : 'Completed';
  String get inboxHeadline => isZh ? '工作队列' : 'Work queue';
  String get todayHeadline => isZh ? '今日队列' : 'Today queue';
  String get completedHeadline => isZh ? '已完成工作' : 'Finished work';
  String get inboxMessage => isZh
      ? '主队列保持截止日期、优先级与备注清晰可见，减少多余界面干扰。'
      : 'The main queue keeps due dates, urgency, and notes visible without burying the working surface in chrome.';
  String get todayMessage => isZh
      ? '仅展示今日截止的承诺任务，并可随时通过搜索和优先级筛选快速整理。'
      : 'Only the commitments due today stay in view, with search and priority filters ready for triage.';
  String get completedMessage => isZh
      ? '已完成的任务会保存在此，方便回顾、重新打开或归档。'
      : 'Completed work stays reviewable here so outcomes can be audited, reopened, or archived deliberately.';
  String get metricOpen => isZh ? '进行中' : 'Open';
  String get metricToday => isZh ? '今日' : 'Today';
  String get metricPriority => isZh ? '高优' : 'Priority';
  String get priorityDistributionTitle =>
      isZh ? '优先级分布' : 'Priority distribution';
  String get liveFeedTitle => isZh ? '实时同步动态' : 'Live sync feed';
  String get liveFeedConnecting => isZh ? '连接中…' : 'Connecting…';
  String get liveFeedLive => isZh ? '在线' : 'Live';
  String get liveFeedOffline => isZh ? '离线' : 'Offline';
  String get liveFeedWaiting => isZh ? '等待同步通知…' : 'Waiting for sync notices…';
  String get settingsHeadline => isZh ? '调整工作区。' : 'Tune the workspace.';
  String get appearanceTitle => isZh ? '外观' : 'Appearance';
  String get workflowDefaultsTitle => isZh ? '工作流默认值' : 'Workflow defaults';
  String get storageAndDeliveryTitle => isZh ? '存储与同步' : 'Storage and delivery';
  String get compactRowsLabel => isZh ? '使用紧凑任务行' : 'Use compact task rows';
  String get saveSettings => isZh ? '保存设置' : 'Save settings';
}

final class _TodoStringsDelegate extends LocalizationsDelegate<TodoStrings> {
  const _TodoStringsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'en' || locale.languageCode == 'zh';

  @override
  Future<TodoStrings> load(Locale locale) {
    return SynchronousFuture<TodoStrings>(
      TodoStrings._(locale.languageCode == 'zh'),
    );
  }

  @override
  bool shouldReload(_TodoStringsDelegate old) => false;
}

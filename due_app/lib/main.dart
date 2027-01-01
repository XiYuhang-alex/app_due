import 'dart:convert';
import 'dart:io' show HttpClient;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart'
    as fln;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 先恢复语言，保证启动时重建的提醒文案语言正确
  final prefs = await SharedPreferences.getInstance();
  if ((prefs.getString('due-locale') ?? 'zh') == 'vi') {
    DueApp.localeNotifier.value = const Locale('vi', 'VN');
  }
  final tasks = await loadTasks() ?? seedTasks();
  categoriesNotifier.value = await loadCategories();
  await initNotifications();
  await rescheduleAllReminders(tasks);
  runApp(DueApp(initialTasks: tasks));
}

const _seedColor = Color(0xFF6750A4);

/* ---------------------------- 通知提醒 ---------------------------- */

final fln.FlutterLocalNotificationsPlugin _notif =
    fln.FlutterLocalNotificationsPlugin();
bool _notifReady = false;

// 提前 30 分钟提醒
const _remindLead = Duration(minutes: 30);

const fln.NotificationDetails _notifDetails = fln.NotificationDetails(
  android: fln.AndroidNotificationDetails(
    // 渠道 id 变更会创建新渠道，才能应用新的声音/重要性设置
    'due_reminders_v2',
    '待办提醒',
    channelDescription: '按待办截止时间提前 30 分钟提醒',
    importance: fln.Importance.high,
    priority: fln.Priority.high,
    category: fln.AndroidNotificationCategory.reminder,
    playSound: true,
    enableVibration: true,
    ticker: 'Due',
  ),
);

Future<void> initNotifications() async {
  try {
    tzdata.initializeTimeZones();
    const settings = fln.InitializationSettings(
      android: fln.AndroidInitializationSettings('@mipmap/ic_launcher'),
    );
    await _notif.initialize(settings);
    _notifReady = true;
    final android = _notif.resolvePlatformSpecificImplementation<
        fln.AndroidFlutterLocalNotificationsPlugin>();
    await android?.requestNotificationsPermission();
    // Android 12+ 需要精确闹钟权限，否则系统会把提醒推迟
    try {
      final canExact =
          await android?.canScheduleExactNotifications() ?? true;
      if (!canExact) {
        await android?.requestExactAlarmsPermission();
      }
    } catch (e) {
      debugPrint('request exact alarm permission failed: $e');
    }
  } catch (e) {
    debugPrint('initNotifications failed: $e');
  }
}

int notifIdFor(String taskId) => taskId.hashCode & 0x7fffffff;

Future<void> scheduleTaskReminder(Task task) async {
  if (!_notifReady || !task.remind || task.done) return;
  final now = DateTime.now();
  if (!task.due.isAfter(now)) {
    await cancelTaskReminder(task);
    return;
  }
  final loc = AppLocalizations(DueApp.localeNotifier.value);
  final title = loc.tr('notif_title');
  final body = loc.tr('notif_body', params: {
    'name': task.name,
    'time': hhmm(task.due),
  });
  // 统一提前 30 分钟提醒；不足 30 分钟的任务立即提醒
  var remindAt = task.due.subtract(_remindLead);
  if (!remindAt.isAfter(now)) {
    remindAt = now.add(const Duration(seconds: 3));
  }
  final when = tz.TZDateTime.from(remindAt, tz.local);
  // 依次尝试：精确 → 非精确，尽量保证准时
  const modes = [
    fln.AndroidScheduleMode.exactAllowWhileIdle,
    fln.AndroidScheduleMode.inexactAllowWhileIdle,
  ];
  for (final mode in modes) {
    try {
      await _notif.zonedSchedule(
        notifIdFor(task.id),
        title,
        body,
        when,
        _notifDetails,
        androidScheduleMode: mode,
      );
      return;
    } catch (e) {
      debugPrint('schedule with $mode failed: $e');
    }
  }
}

Future<void> cancelTaskReminder(Task task) async {
  if (!_notifReady) return;
  try {
    await _notif.cancel(notifIdFor(task.id));
  } catch (e) {
    debugPrint('cancelTaskReminder failed: $e');
  }
}

/// 启动或切换语言时重建全部提醒
Future<void> rescheduleAllReminders(List<Task> tasks) async {
  if (!_notifReady) return;
  try {
    await _notif.cancelAll();
    for (final task in tasks) {
      if (task.remind && !task.done && task.due.isAfter(DateTime.now())) {
        await scheduleTaskReminder(task);
      }
    }
  } catch (e) {
    debugPrint('rescheduleAllReminders failed: $e');
  }
}

/* ------------------------------ DueApp ------------------------------ */

class DueApp extends StatefulWidget {
  const DueApp({super.key, required this.initialTasks});

  final List<Task> initialTasks;

  /// 全局语言状态：供子组件用 DueApp.localeNotifier.value.languageCode 访问
  static final ValueNotifier<Locale> localeNotifier =
      ValueNotifier(const Locale('zh', 'CN'));

  static Future<void> setLocale(Locale l) async {
    localeNotifier.value = l;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('due-locale', l.languageCode);
  }

  /// 全局明暗模式：system / light / dark
  static final ValueNotifier<ThemeMode> themeModeNotifier =
      ValueNotifier(ThemeMode.system);

  static Future<void> setThemeMode(ThemeMode mode) async {
    themeModeNotifier.value = mode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('due-theme', mode.name);
  }

  @override
  State<DueApp> createState() => _DueAppState();
}

class _DueAppState extends State<DueApp> {
  @override
  void initState() {
    super.initState();
    _loadPrefs();
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    // 首次启动跟随系统语言（仅支持 zh / vi）
    final systemLang =
        WidgetsBinding.instance.platformDispatcher.locale.languageCode;
    final code =
        prefs.getString('due-locale') ?? (systemLang == 'vi' ? 'vi' : 'zh');
    if (code == 'vi') {
      DueApp.localeNotifier.value = const Locale('vi', 'VN');
    }
    final theme = prefs.getString('due-theme');
    if (theme != null) {
      DueApp.themeModeNotifier.value = ThemeMode.values.firstWhere(
        (m) => m.name == theme,
        orElse: () => ThemeMode.system,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: DueApp.localeNotifier,
      builder: (context, locale, _) {
        return ValueListenableBuilder<ThemeMode>(
          valueListenable: DueApp.themeModeNotifier,
          builder: (context, mode, _) => MaterialApp(
          debugShowCheckedModeBanner: false,
          title: AppLocalizations.lookup(locale, 'app_title'),
          localizationsDelegates: const [
            AppLocalizationsDelegate(),
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: const [
            Locale('zh', 'CN'),
            Locale('vi', 'VN'),
          ],
          locale: locale,
          themeMode: mode,
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.light,
            colorScheme: ColorScheme.fromSeed(seedColor: _seedColor),
            scaffoldBackgroundColor: Colors.white,
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
                seedColor: _seedColor, brightness: Brightness.dark),
            scaffoldBackgroundColor: const Color(0xFF09090B),
          ),
          home: HomePage(initialTasks: widget.initialTasks),
          ),
        );
      },
    );
  }
}

/* ------------------------------ 数据模型 ------------------------------ */

enum TaskFilter { all, done, todo }

enum Importance { extreme, normal }

extension ImportanceLabel on Importance {
  String get labelKey => this == Importance.extreme ? 'imp_extreme' : 'imp_normal';
}

/* ---------------------------- 分类模型 ---------------------------- */

class TaskCategory {
  const TaskCategory({
    required this.id,
    required this.emoji,
    required this.colorValue,
    this.name,
    this.builtin = false,
  });

  /// 内置分类 id：study / work / life / sport；自定义分类以 custom_ 开头
  final String id;
  final String emoji;
  final int colorValue;

  /// 自定义分类的用户输入名称；内置分类为 null（走 i18n）
  final String? name;
  final bool builtin;

  bool get isCustom => !builtin;

  Color get color => Color(colorValue);

  String label(AppLocalizations? t) =>
      builtin ? (t?.tr('category_$id') ?? id) : (name ?? id);

  Map<String, dynamic> toJson() => {
        'id': id,
        'emoji': emoji,
        'color': colorValue,
        'name': name,
        'builtin': builtin,
      };

  factory TaskCategory.fromJson(Map<String, dynamic> json) => TaskCategory(
        id: json['id'] as String,
        emoji: json['emoji'] as String? ?? '🏷️',
        colorValue: (json['color'] as num?)?.toInt() ?? 0xFF6750A4,
        name: json['name'] as String?,
        builtin: json['builtin'] as bool? ?? false,
      );
}

const List<TaskCategory> builtinCategories = [
  TaskCategory(id: 'study', emoji: '📚', colorValue: 0xFF4F46E5, builtin: true),
  TaskCategory(id: 'work', emoji: '💼', colorValue: 0xFF0EA5E9, builtin: true),
  TaskCategory(id: 'life', emoji: '🏠', colorValue: 0xFF10B981, builtin: true),
  TaskCategory(id: 'sport', emoji: '🏃', colorValue: 0xFFF59E0B, builtin: true),
];

final ValueNotifier<List<TaskCategory>> categoriesNotifier =
    ValueNotifier<List<TaskCategory>>(List.of(builtinCategories));

TaskCategory categoryById(String id) {
  for (final c in categoriesNotifier.value) {
    if (c.id == id) return c;
  }
  return builtinCategories.first;
}

const _categoryStorageKey = 'due.categories.v1';

Future<List<TaskCategory>> loadCategories() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_categoryStorageKey);
  if (raw == null) return List.of(builtinCategories);
  try {
    final list = (jsonDecode(raw) as List<dynamic>)
        .map((e) => TaskCategory.fromJson(e as Map<String, dynamic>))
        .toList();
    // 内置分类始终存在且排在最前
    final custom = list.where((c) => !c.builtin).toList();
    return [...builtinCategories, ...custom];
  } catch (_) {
    return List.of(builtinCategories);
  }
}

Future<void> saveCategories() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    _categoryStorageKey,
    jsonEncode(categoriesNotifier.value.map((c) => c.toJson()).toList()),
  );
}

Future<TaskCategory> addCategory(
    String name, String emoji, int colorValue) async {
  final cat = TaskCategory(
    id: 'custom_${DateTime.now().microsecondsSinceEpoch}',
    emoji: emoji,
    colorValue: colorValue,
    name: name,
  );
  categoriesNotifier.value = [...categoriesNotifier.value, cat];
  await saveCategories();
  return cat;
}

Future<void> deleteCategory(TaskCategory cat) async {
  categoriesNotifier.value =
      categoriesNotifier.value.where((c) => c.id != cat.id).toList();
  await saveCategories();
}

const _emojiPresets = [
  '📚', '💼', '🏠', '🏃', '🎯', '💡', '🎵', '🍔',
  '✈️', '💊', '🐱', '🎮', '💰', '🌱', '📝', '❤️',
];

const _colorPresets = [
  0xFF4F46E5, 0xFF0EA5E9, 0xFF10B981, 0xFFF59E0B, 0xFFEF4444,
  0xFFEC4899, 0xFF8B5CF6, 0xFF14B8A6, 0xFF6366F1, 0xFF84CC16,
];

/// 新建自定义分类弹窗
Future<TaskCategory?> showCreateCategoryDialog(BuildContext context) async {
  final t = AppLocalizations.of(context);
  final nameCtrl = TextEditingController();
  String emoji = _emojiPresets[4];
  int colorValue = _colorPresets[0];

  final result = await showDialog<TaskCategory?>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDlg) {
        final scheme = Theme.of(ctx).colorScheme;
        return AlertDialog(
          title: Text(t?.tr('category_new_title') ?? '新建分类'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  maxLength: 12,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: t?.tr('category_name') ?? '分类名称',
                    counterText: '',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                Text(t?.tr('category_emoji') ?? '图标',
                    style: TextStyle(
                        fontSize: 13, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final e in _emojiPresets)
                      InkWell(
                        onTap: () => setDlg(() => emoji = e),
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            color: emoji == e
                                ? scheme.primaryContainer
                                : Colors.transparent,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child:
                              Text(e, style: const TextStyle(fontSize: 20)),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(t?.tr('category_color') ?? '颜色',
                    style: TextStyle(
                        fontSize: 13, color: scheme.onSurfaceVariant)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in _colorPresets)
                      InkWell(
                        onTap: () => setDlg(() => colorValue = c),
                        customBorder: const CircleBorder(),
                        child: Container(
                          width: 30,
                          height: 30,
                          decoration: BoxDecoration(
                            color: Color(c),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: colorValue == c
                                  ? scheme.onSurface
                                  : Colors.transparent,
                              width: 2.5,
                            ),
                          ),
                          child: colorValue == c
                              ? const Icon(Icons.check,
                                  size: 16, color: Colors.white)
                              : null,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(t?.tr('cancel') ?? '取消'),
            ),
            FilledButton(
              onPressed: () async {
                final name = nameCtrl.text.trim();
                if (name.isEmpty) return;
                final cat = await addCategory(name, emoji, colorValue);
                if (ctx.mounted) Navigator.of(ctx).pop(cat);
              },
              child: Text(t?.tr('save') ?? '保存'),
            ),
          ],
        );
      },
    ),
  );
  nameCtrl.dispose();
  return result;
}

/// 删除自定义分类（二次确认）
Future<bool> confirmDeleteCategory(
    BuildContext context, TaskCategory cat) async {
  final t = AppLocalizations.of(context);
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(t?.tr('category_delete_q') ?? '删除分类？'),
      content: Text(t?.tr('category_delete_desc',
              params: {'name': cat.name ?? ''}) ??
          ''),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: Text(t?.tr('cancel') ?? '取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(t?.tr('delete') ?? '删除'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await deleteCategory(cat);
  return true;
}

/// 分类选择器（ChoiceChip 横排 + 新建入口），供各表单复用
Widget categoryPicker({
  required BuildContext context,
  required String selectedId,
  required ValueChanged<String> onSelected,
}) {
  return ValueListenableBuilder<List<TaskCategory>>(
    valueListenable: categoriesNotifier,
    builder: (ctx, cats, _) {
      final t = AppLocalizations.of(ctx);
      return Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final c in cats)
            GestureDetector(
              onLongPress: c.isCustom
                  ? () async {
                      final deleted = await confirmDeleteCategory(ctx, c);
                      if (deleted && selectedId == c.id) onSelected('study');
                    }
                  : null,
              child: ChoiceChip(
                avatar: Text(c.emoji, style: const TextStyle(fontSize: 14)),
                label: Text(c.label(t)),
                selected: selectedId == c.id,
                onSelected: (_) => onSelected(c.id),
              ),
            ),
          ActionChip(
            avatar: const Icon(Icons.add, size: 16),
            label: Text(t?.tr('category_new') ?? '新建分类'),
            onPressed: () async {
              final created = await showCreateCategoryDialog(ctx);
              if (created != null) onSelected(created.id);
            },
          ),
        ],
      );
    },
  );
}

class Task {
  Task({
    required this.id,
    required this.name,
    required this.due,
    required this.importance,
    required this.remind,
    required this.categoryId,
    this.done = false,
  });

  final String id;
  final String name;
  final DateTime due;
  final Importance importance;
  final bool remind;
  final String categoryId;
  bool done;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'due': due.millisecondsSinceEpoch,
        'importance': importance.name,
        'remind': remind,
        'category': categoryId,
        'done': done,
      };

  factory Task.fromJson(Map<String, dynamic> json) {
    return Task(
      id: json['id'] as String,
      name: json['name'] as String,
      due: DateTime.fromMillisecondsSinceEpoch(json['due'] as int),
      importance: Importance.values.byName(json['importance'] as String),
      remind: json['remind'] as bool,
      // 兼容旧数据：没有 category 字段时默认 study
      categoryId: json['category'] as String? ?? 'study',
      done: json['done'] as bool? ?? false,
    );
  }
}

const _storageKey = 'due.tasks.v1';

Future<List<Task>?> loadTasks() async {
  final prefs = await SharedPreferences.getInstance();
  final raw = prefs.getString(_storageKey);
  if (raw == null) return null;
  final list = jsonDecode(raw) as List<dynamic>;
  return list
      .map((e) => Task.fromJson(e as Map<String, dynamic>))
      .toList();
}

Future<void> saveTasks(List<Task> tasks) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setString(
    _storageKey,
    jsonEncode(tasks.map((t) => t.toJson()).toList()),
  );
}

List<Task> seedTasks() {
  final now = DateTime.now();
  DateTime at(int dayOffset, int hour, int minute) =>
      DateTime(now.year, now.month, now.day + dayOffset, hour, minute);

  return [
    Task(
        id: 't1',
        name: '提交 Flutter 动画作业',
        due: at(0, 23, 0),
        importance: Importance.extreme,
        remind: true,
        categoryId: 'study',
        done: true),
    Task(
        id: 't2',
        name: '完成移动开发课程实验报告',
        due: at(0, 22, 0),
        importance: Importance.extreme,
        remind: true,
        categoryId: 'study'),
    Task(
        id: 't3',
        name: '背 30 个英语单词',
        due: at(0, 21, 0),
        importance: Importance.normal,
        remind: false,
        categoryId: 'study'),
    Task(
        id: 't4',
        name: '给妈妈打电话',
        due: at(0, 20, 0),
        importance: Importance.normal,
        remind: false,
        categoryId: 'life',
        done: true),
    Task(
        id: 't5',
        name: '跑步 3 公里',
        due: at(0, 19, 30),
        importance: Importance.normal,
        remind: false,
        categoryId: 'sport'),
    Task(
        id: 't6',
        name: '交社团活动报名表',
        due: at(1, 12, 0),
        importance: Importance.extreme,
        remind: true,
        categoryId: 'life'),
  ];
}

/* ------------------------------ 本地化 ------------------------------ */

class AppLocalizations {
  final Locale locale;
  AppLocalizations(this.locale);

  static AppLocalizations? of(BuildContext context) {
    return Localizations.of<AppLocalizations>(context, AppLocalizations);
  }

  static const Map<String, Map<String, String>> _dict = {
    'zh': {
      'hero_title': '今天也要加油鸭',
      'progress_format': '已完成 {done} / {total} 项',
      'quick_label': '新增待办',
      'quick_support': '回车或点击"添加"即可快速创建',
      'quick_hint': '长按时间改日期 · 长按添加高级',
      'add': '添加',
      'add_title': '新增待办',
      'detail_title': '待办详情',
      'name': '名称',
      'name_support': '为待办取一个清晰的名称',
      'due_date': '截止日期',
      'due_time': '截止时间',
      'importance': '重要度',
      'remind': '提醒',
      'remind_q': '是否开启提醒',
      'current_colon': '当前：',
      'status': '状态',
      'time_support': '可自由选择日期与时间，默认今天 22:00',
      'save': '保存',
      'save_hint': '保存后按截止时间与重要度自动排序',
      'mark_done': '标记为已完成',
      'mark_undone': '撤销完成',
      'imp_normal': '一般',
      'imp_extreme': '极其',
      'filter_all': '全部',
      'filter_done': '已完成',
      'filter_todo': '未完成',
      'filter_count': '{label} · {count} 项',
      'filter_count_with_total': '{label} · {count} 项 / 共 {total} 项',
      'sort_by': '按截止时间 + 重要度排序',
      'pull_refresh': '下拉刷新',
      'refresh_done': '已刷新',
      'today': '今天',
      'tomorrow': '明天',
      'day_after': '后天',
      'next_monday': '下周一',
      'pick_date_dotdot': '选日期…',
      'pick_date': '选择日期',
      'pick_deadline': '选择截止时间',
      'cancel': '取消',
      'confirm': '确定',
      'enable_remind': '开启提醒',
      'bs_title': '高级新增',
      'no': '否',
      'yes': '是',
      'remind_on': '已开启',
      'remind_off': '未开启',
      'done_state': '已完成',
      'todo_state': '未完成',
      'done_ok': '已完成，继续加油',
      'done_undo': '已撤销完成',
      'select_date': '请输入待办名称',
      'added_ok': '已添加「{name}」，截止 {date} {time}',
      'added_quick': '已添加「{name}」· {date} {time} / {imp}',
      'enter_name': '请输入待办名称，或点击右下角 + 详细新增',
      'focus_more': '还有 {n} 条未完成',
      'focus_none': '还没有待办，点击右下角 + 新增',
      'focus_done_none': '还没有已完成的待办',
      'focus_todo_all_done': '太棒了，今天的待办全部完成',
      'category_study': '学习',
      'category_work': '工作',
      'category_life': '生活',
      'category_sport': '运动',
      'urgent_overdue': '已逾期',
      'urgent_soon': '🔴 即将截止',
      'urgent_today': '🟡 今日待办',
      'urgent_plan': '🔵 计划中',
      'celebrate_title': '全部完成',
      'celebrate_desc': '今日所有待办已完成',
      'celebrate_hint': '点击右下角 + 添加新的待办',
      'day_label_today': '今天',
      'day_label_tomorrow': '明天',
      'day_label_day_after': '后天',
      'day_label_format': '{m}月{d}日',
      'day_label_format_yr': '{y}年{m}月{d}日',
      'deadline_label_format': '{day}截止 · {state}',
      'sort_rule': '排序规则：截止时间越近越靠前，同一时刻重要度高的在前',
      'err_enter_name': '请输入待办名称',
      'empty_all': '还没有任务',
      'empty_done': '还没有已完成的任务',
      'empty_todo': '太棒了，全部任务都完成了',
      'delete_q': '删除待办？',
      'delete_desc': '「{name}」删除后无法恢复。',
      'delete': '删除',
      'deleted': '已删除「{name}」',
      'sort_tooltip': '排序规则',
      'add_fab': '新增待办',
      'language': '语言',
      'language_zh': '简体中文',
      'language_vi': 'Tiếng Việt',
      'week_zh': '周日|周一|周二|周三|周四|周五|周六',
      'hero_date_format': '{m}月{d}日 · {weekday}',
      'app_title': 'Due 当务',
      'notif_title': '待办提醒',
      'theme_toggle': '亮色 / 暗色',
      'today_section': '今日待办',
      'err_time_past': '截止时间不能早于现在',
      'notif_body': '「{name}」还有 30 分钟截止（{time}）',
      'category_new': '新建分类',
      'category_new_title': '新建分类',
      'category_name': '分类名称',
      'category_emoji': '图标',
      'category_color': '颜色',
      'category_need_name': '请输入分类名称',
      'category_custom_hint': '长按自定义分类可删除',
      'category_delete_q': '删除分类？',
      'category_delete_desc': '删除「{name}」后，使用它的待办会归到「学习」。',
      'category_created': '已创建分类「{name}」',
      'category_deleted': '已删除分类「{name}」',
    },
    'vi': {
      'hero_title': 'Cố lên hôm nay nhé',
      'progress_format': 'Đã hoàn thành {done} / {total} việc',
      'quick_label': 'Thêm việc',
      'quick_support': 'Nhấn Enter hoặc bấm "Thêm" để tạo nhanh',
      'quick_hint': 'Giữ lâu giờ để đổi ngày · Giữ lâu Thêm để mở nâng cao',
      'add': 'Thêm',
      'add_title': 'Thêm việc mới',
      'detail_title': 'Chi tiết việc',
      'name': 'Tên',
      'name_support': 'Đặt tên rõ ràng cho việc',
      'due_date': 'Ngày hạn',
      'due_time': 'Giờ hạn',
      'importance': 'Mức độ quan trọng',
      'remind': 'Nhắc nhở',
      'remind_q': 'Bật nhắc nhở?',
      'current_colon': 'Hiện tại: ',
      'status': 'Trạng thái',
      'time_support': 'Chọn ngày giờ tự do, mặc định hôm nay 22:00',
      'save': 'Lưu',
      'save_hint': 'Tự động sắp xếp theo giờ hạn và mức độ quan trọng',
      'mark_done': 'Đánh dấu đã hoàn thành',
      'mark_undone': 'Hủy hoàn thành',
      'imp_normal': 'Bình thường',
      'imp_extreme': 'Rất quan trọng',
      'filter_all': 'Tất cả',
      'filter_done': 'Đã xong',
      'filter_todo': 'Chưa xong',
      'filter_count': '{label} · {count} việc',
      'filter_count_with_total': '{label} · {count}/{total} việc',
      'sort_by': 'Theo giờ hạn + quan trọng',
      'pull_refresh': 'Kéo xuống làm mới',
      'refresh_done': 'Đã làm mới',
      'today': 'Hôm nay',
      'tomorrow': 'Ngày mai',
      'day_after': 'Ngày kia',
      'next_monday': 'Thứ Hai tới',
      'pick_date_dotdot': 'Chọn ngày…',
      'pick_date': 'Chọn ngày',
      'pick_deadline': 'Chọn giờ hạn',
      'cancel': 'Hủy',
      'confirm': 'Xác nhận',
      'enable_remind': 'Bật nhắc nhở',
      'bs_title': 'Thêm nâng cao',
      'no': 'Không',
      'yes': 'Có',
      'remind_on': 'Đã bật',
      'remind_off': 'Chưa bật',
      'done_state': 'Đã hoàn thành',
      'todo_state': 'Chưa hoàn thành',
      'done_ok': 'Đã hoàn thành, cố lên nhé',
      'done_undo': 'Đã hủy hoàn thành',
      'select_date': 'Vui lòng nhập tên việc',
      'added_ok': 'Đã thêm "{name}", hạn {date} {time}',
      'added_quick': 'Đã thêm "{name}" · {date} {time} / {imp}',
      'enter_name': 'Vui lòng nhập tên việc, hoặc bấm + để thêm chi tiết',
      'focus_more': 'Còn {n} việc chưa xong',
      'focus_none': 'Chưa có việc nào, bấm + để thêm',
      'focus_done_none': 'Chưa có việc đã hoàn thành',
      'focus_todo_all_done': 'Tuyệt vời, hôm nay hết việc rồi',
      'category_study': 'Học tập',
      'category_work': 'Công việc',
      'category_life': 'Cuộc sống',
      'category_sport': 'Thể thao',
      'urgent_overdue': 'Quá hạn',
      'urgent_soon': '🔴 Sắp hết hạn',
      'urgent_today': '🟡 Việc hôm nay',
      'urgent_plan': '🔵 Đang lên kế hoạch',
      'celebrate_title': 'Hoàn thành hết',
      'celebrate_desc': 'Tất cả việc hôm nay đã xong',
      'celebrate_hint': 'Bấm + để thêm việc mới',
      'day_label_today': 'Hôm nay',
      'day_label_tomorrow': 'Ngày mai',
      'day_label_day_after': 'Ngày kia',
      'day_label_format': '{d} tháng {m}',
      'day_label_format_yr': '{d} tháng {m}, {y}',
      'deadline_label_format': 'Hạn {day} · {state}',
      'sort_rule': 'Sắp xếp: hạn gần nhất ở trước, cùng giờ thì quan trọng cao hơn ở trước',
      'err_enter_name': 'Vui lòng nhập tên việc',
      'empty_all': 'Chưa có việc nào',
      'empty_done': 'Chưa có việc đã hoàn thành',
      'empty_todo': 'Tuyệt vời, tất cả việc đã xong',
      'delete_q': 'Xóa việc?',
      'delete_desc': '"{name}" xóa không thể khôi phục.',
      'delete': 'Xóa',
      'deleted': 'Đã xóa "{name}"',
      'sort_tooltip': 'Quy tắc sắp xếp',
      'add_fab': 'Thêm việc',
      'language': 'Ngôn ngữ',
      'language_zh': '简体中文',
      'language_vi': 'Tiếng Việt',
      'week_vi': 'Chủ Nhật|Thứ Hai|Thứ Ba|Thứ Tư|Thứ Năm|Thứ Sáu|Thứ Bảy',
      'hero_date_format': '{d} tháng {m} · {weekday}',
      'app_title': 'Due Khi Việc',
      'notif_title': 'Nhắc nhở việc',
      'theme_toggle': 'Sáng / Tối',
      'today_section': 'Việc hôm nay',
      'err_time_past': 'Thời hạn không được sớm hơn hiện tại',
      'notif_body': '"{name}" còn 30 phút nữa là đến hạn lúc {time}',
      'category_new': 'Nhóm mới',
      'category_new_title': 'Tạo nhóm mới',
      'category_name': 'Tên nhóm',
      'category_emoji': 'Biểu tượng',
      'category_color': 'Màu',
      'category_need_name': 'Vui lòng nhập tên nhóm',
      'category_custom_hint': 'Giữ lâu nhóm tự tạo để xóa',
      'category_delete_q': 'Xóa nhóm?',
      'category_delete_desc':
          'Sau khi xóa "{name}", các việc thuộc nhóm này sẽ chuyển về "Học tập".',
      'category_created': 'Đã tạo nhóm "{name}"',
      'category_deleted': 'Đã xóa nhóm "{name}"',
    },
  };

  List<String> getWeekdays() {
    final list = _dict[locale.languageCode]?['week_zh'] ??
        _dict['zh']!['week_zh']!;
    return list.split('|');
  }

  String tr(String key, {Map<String, String>? params}) {
    final fallback = _dict['zh']!;
    final lang = _dict[locale.languageCode] ?? fallback;
    String s = lang[key] ?? fallback[key] ?? key;
    if (params != null) {
      params.forEach((k, v) {
        s = s.replaceAll('{$k}', v);
      });
    }
    return s;
  }

  /// 无需 BuildContext 的静态字典查询，给 MaterialApp.title 等场景用
  static String lookup(Locale locale, String key) {
    final fallback = _dict['zh']!;
    final lang = _dict[locale.languageCode] ?? fallback;
    return lang[key] ?? fallback[key] ?? key;
  }
}

class AppLocalizationsDelegate
    extends LocalizationsDelegate<AppLocalizations> {
  const AppLocalizationsDelegate();

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'zh' || locale.languageCode == 'vi';

  @override
  Future<AppLocalizations> load(Locale locale) async {
    return AppLocalizations(locale);
  }

  @override
  bool shouldReload(covariant LocalizationsDelegate<AppLocalizations> old) =>
      false;
}

/* ------------------------------ 工具函数 ------------------------------ */

String two(int v) => v.toString().padLeft(2, '0');

String hhmm(DateTime d) => '${two(d.hour)}:${two(d.minute)}';

String dateStr(DateTime d) => '${d.year}/${two(d.month)}/${two(d.day)}';

/// 返回本地化的 day label（BuildContext 用于 i18n）
String dayLabel(BuildContext context, DateTime d) {
  final t = AppLocalizations.of(context);
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final target = DateTime(d.year, d.month, d.day);
  final diff = target.difference(today).inDays;

  if (diff == 0) return t?.tr('day_label_today') ?? '今天';
  if (diff == 1) return t?.tr('day_label_tomorrow') ?? '明天';
  if (diff == 2) return t?.tr('day_label_day_after') ?? '后天';

  if (d.year == now.year) {
    return t?.tr('day_label_format',
            params: {'d': '${d.day}', 'm': '${d.month}'}) ??
        '${d.month}月${d.day}日';
  }
  return t?.tr('day_label_format_yr',
          params: {'d': '${d.day}', 'm': '${d.month}', 'y': '${d.year}'}) ??
      '${d.year}年${d.month}月${d.day}日';
}

/// Hero 顶部日期文字（国际化）
String heroDate(BuildContext context) {
  final t = AppLocalizations.of(context);
  final now = DateTime.now();
  final isVi = t?.locale.languageCode == 'vi';
  // 从字典取星期数组字符串，按 | 分割
  final weekStr = t?.tr(isVi ? 'week_vi' : 'week_zh') ??
      '周日|周一|周二|周三|周四|周五|周六';
  final week = weekStr.split('|');
  // Dart DateTime.weekday: 1=Monday..7=Sunday
  final wdIndex = now.weekday - 1;
  final weekdayName = week[wdIndex];

  return t?.tr('hero_date_format',
          params: {
            'm': '${now.month}',
            'd': '${now.day}',
            'weekday': weekdayName,
          }) ??
      '${now.month}月${now.day}日 · $weekdayName';
}

DateTime _nextWeekday(DateTime from, int targetWeekday) {
  var d = from.add(const Duration(days: 1));
  while (d.weekday != targetWeekday) {
    d = d.add(const Duration(days: 1));
  }
  return d;
}

int _impRank(Importance i) => i == Importance.extreme ? 0 : 1;

/* ---------------------------- 每日激励语 ---------------------------- */

class DailyQuote {
  const DailyQuote(this.text, [this.author]);

  final String text;
  final String? author;

  Map<String, dynamic> toJson() => {'t': text, 'a': author};

  static DailyQuote? fromCache(String raw) {
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final text = (m['t'] as String?)?.trim();
      if (text == null || text.isEmpty) return null;
      final author = (m['a'] as String?)?.trim();
      return DailyQuote(text, (author == null || author.isEmpty) ? null : author);
    } catch (_) {
      return null;
    }
  }
}

/// 本地兜底语录（离线 / 请求失败时使用）
const Map<String, List<String>> _quoteBank = {
  'zh': [
    '完成比完美更重要',
    '一步一步来，别急',
    '专注眼前这一件事',
    '今天多走一步，明天就轻一点',
    '坚持是唯一的天赋',
  ],
  'vi': [
    'Hoàn thành tốt hơn hoàn hảo',
    'Từng bước một, đừng vội',
    'Tập trung vào việc trước mắt',
    'Hôm nay thêm một bước, ngày mai nhẹ hơn',
    'Kiên trì là tài năng duy nhất',
  ],
};

DailyQuote _localQuote(String lang) {
  final list = _quoteBank[lang] ?? _quoteBank['zh']!;
  return DailyQuote(list[DateTime.now().day % list.length]);
}

String _quoteCacheKey(String lang) {
  final now = DateTime.now();
  final d = '${now.year}-${now.month.toString().padLeft(2, '0')}'
      '-${now.day.toString().padLeft(2, '0')}';
  return 'due-quote-$lang-$d';
}

/// 在线获取每日一句（一言 API），超时或失败返回 null
Future<DailyQuote?> fetchOnlineQuote() async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final req = await client
        .getUrl(Uri.parse(
            'https://v1.hitokoto.cn/?c=k&c=d&encode=json&charset=utf-8'))
        .timeout(const Duration(seconds: 5));
    final res = await req.close().timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) return null;
    final body = await res.transform(utf8.decoder).join();
    final map = jsonDecode(body) as Map<String, dynamic>;
    final text = (map['hitokoto'] as String?)?.trim();
    if (text == null || text.isEmpty) return null;
    final from = (map['from'] as String?)?.trim();
    return DailyQuote(text, (from == null || from.isEmpty) ? null : from);
  } catch (e) {
    debugPrint('fetchOnlineQuote failed: $e');
    return null;
  } finally {
    client.close(force: true);
  }
}

/* ------------------------------ 首页 ------------------------------ */

class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.initialTasks});

  final List<Task> initialTasks;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final List<Task> _tasks = List.of(widget.initialTasks);
  final TextEditingController _quickCtrl = TextEditingController();
  final FocusNode _quickFocus = FocusNode();
  TaskFilter _filter = TaskFilter.all;

  bool _quickFocused = false;
  bool _chipResetting = false;
  DateTime _quickDue = _defaultQuickDue();
  Importance _quickImportance = Importance.normal;

  /// AnimatedList 的镜像数据与状态 key
  List<Task> _listItems = [];

  /// 每日激励语（网络获取，失败用本地库兜底）
  DailyQuote? _quote;
  GlobalKey<AnimatedListState> _listKey = GlobalKey<AnimatedListState>();

  static DateTime _defaultQuickDue() {
    final now = DateTime.now();
    var due = DateTime(now.year, now.month, now.day, 22, 0);
    // 已过 22:00 时顺延到明天，避免快捷新增直接生成过期任务
    if (!due.isAfter(now)) due = due.add(const Duration(days: 1));
    return due;
  }

  void _persist() {
    saveTasks(_tasks);
  }

  @override
  void initState() {
    super.initState();
    _quickFocus.addListener(_onQuickFocusChange);
    _listItems = List.of(_visible);
    DueApp.localeNotifier.addListener(_onLocaleChangedForQuote);
    _loadQuote();
  }

  /* -------------------- 每日激励语 -------------------- */

  void _onLocaleChangedForQuote() {
    setState(() => _quote = null);
    _loadQuote();
  }

  Future<void> _loadQuote() async {
    final lang = DueApp.localeNotifier.value.languageCode;
    final prefs = await SharedPreferences.getInstance();
    final cached = prefs.getString(_quoteCacheKey(lang));
    if (cached != null) {
      final q = DailyQuote.fromCache(cached);
      if (q != null) {
        if (mounted) setState(() => _quote = q);
        return;
      }
    }
    if (lang != 'zh') {
      if (mounted) setState(() => _quote = _localQuote(lang));
      return;
    }
    final q = await fetchOnlineQuote() ?? _localQuote(lang);
    await prefs.setString(_quoteCacheKey(lang), jsonEncode(q.toJson()));
    if (mounted) setState(() => _quote = q);
  }

  /* -------------------- 列表增删动画 -------------------- */

  void _setFilter(TaskFilter f) {
    setState(() {
      _filter = f;
      _listItems = List.of(_visible);
      _listKey = GlobalKey<AnimatedListState>();
    });
  }

  void _addTaskAnimated(Task task) {
    final wasFiltered = _filter != TaskFilter.all;
    setState(() {
      _tasks.add(task);
      _filter = TaskFilter.all;
      if (wasFiltered) {
        _listItems = List.of(_visible);
        _listKey = GlobalKey<AnimatedListState>();
      } else {
        final idx = _visible.indexOf(task);
        _listItems.insert(idx, task);
        _listKey.currentState
            ?.insertItem(idx, duration: const Duration(milliseconds: 340));
      }
    });
    _persist();
    if (task.remind) scheduleTaskReminder(task);
  }

  void _removeTaskAnimated(Task task) {
    final idx = _listItems.indexOf(task);
    setState(() {
      if (idx >= 0) {
        _listItems.removeAt(idx);
        _listKey.currentState?.removeItem(
          idx,
          (ctx, animation) => _removingCard(task, animation),
          duration: const Duration(milliseconds: 260),
        );
      }
      _tasks.remove(task);
    });
    _persist();
    cancelTaskReminder(task);
  }

  Widget _removingCard(Task task, Animation<double> animation) {
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeInCubic);
    return SizeTransition(
      sizeFactor: curved,
      alignment: Alignment.topCenter,
      child: FadeTransition(opacity: curved, child: _taskCard(task)),
    );
  }

  Widget _animatedItem(Task task, Animation<double> animation) {
    final curved =
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
    return SizeTransition(
      sizeFactor: curved,
      alignment: Alignment.topCenter,
      child: FadeTransition(
        opacity: curved,
        child: SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(0, -0.06),
            end: Offset.zero,
          ).animate(curved),
          child: _taskCard(task),
        ),
      ),
    );
  }

  void _onQuickFocusChange() {
    if (!mounted) return;
    setState(() => _quickFocused = _quickFocus.hasFocus);
  }

  void _resetQuickOptsAnimated() {
    setState(() => _chipResetting = true);
    Future.delayed(const Duration(milliseconds: 260), () {
      if (!mounted) return;
      setState(() {
        _quickDue = _defaultQuickDue();
        _quickImportance = Importance.normal;
        _chipResetting = false;
      });
    });
  }

  @override
  void dispose() {
    _quickCtrl.dispose();
    DueApp.localeNotifier.removeListener(_onLocaleChangedForQuote);
    _quickFocus.removeListener(_onQuickFocusChange);
    _quickFocus.dispose();
    super.dispose();
  }

  List<Task> get _visible {
    final list = _tasks.where((t) {
      if (_filter == TaskFilter.done) return t.done;
      if (_filter == TaskFilter.todo) return !t.done;
      return true;
    }).toList();
    list.sort((a, b) {
      final byDue = a.due.compareTo(b.due);
      if (byDue != 0) return byDue;
      return _impRank(a.importance).compareTo(_impRank(b.importance));
    });
    return list;
  }

  int get _doneCount => _tasks.where((t) => t.done).length;

  double get _progress => _tasks.isEmpty ? 0 : _doneCount / _tasks.length;

  String _filterLabel() {
    final t = AppLocalizations.of(context);
    return switch (_filter) {
      TaskFilter.all => t?.tr('filter_all') ?? '全部',
      TaskFilter.done => t?.tr('filter_done') ?? '已完成',
      TaskFilter.todo => t?.tr('filter_todo') ?? '未完成',
    };
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 2600),
      ));
  }

  void _quickAdd() {
    final name = _quickCtrl.text.trim();
    final t = AppLocalizations.of(context);
    if (name.isEmpty) {
      _snack(t?.tr('err_enter_name') ?? '请输入待办名称');
      return;
    }
    if (!_quickDue.isAfter(DateTime.now())) {
      _snack(t?.tr('err_time_past') ?? '截止时间不能早于现在');
      return;
    }
    FocusScope.of(context).unfocus();
    _addTaskAnimated(Task(
      id: 't${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      due: _quickDue,
      importance: _quickImportance,
      remind: false,
      categoryId: 'study',
    ));
    _quickCtrl.clear();
    _resetQuickOptsAnimated();
    _snack(t?.tr('added_quick',
            params: {
              'name': name,
              'date': dayLabel(context, _quickDue),
              'time': hhmm(_quickDue),
              'imp': t.tr(_quickImportance.labelKey),
            }) ??
        '已添加');
  }

  Future<void> _pickQuickTime() async {
    final now = DateTime.now();
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_quickDue),
      initialEntryMode: TimePickerEntryMode.inputOnly,
      builder: (_, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null) return;
    setState(() {
      _quickDue = DateTime(
        _quickDue.year,
        _quickDue.month,
        _quickDue.day,
        picked.hour,
        picked.minute,
      );
      if (_quickDue.isBefore(DateTime(now.year, now.month, now.day))) {
        _quickDue = _quickDue.add(const Duration(days: 1));
      }
    });
  }

  Future<void> _pickQuickDate() async {
    final t = AppLocalizations.of(context);
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final items = [
      _DatePreset(t?.tr('today') ?? '今天', today),
      _DatePreset(t?.tr('tomorrow') ?? '明天',
          today.add(const Duration(days: 1))),
      _DatePreset(t?.tr('day_after') ?? '后天',
          today.add(const Duration(days: 2))),
      _DatePreset(t?.tr('next_monday') ?? '下周一',
          _nextWeekday(today, DateTime.monday)),
      _DatePreset(t?.tr('pick_date_dotdot') ?? '选日期…', today,
          isCustom: true),
    ];
    final rendered = items.map((p) => SimpleDialogOption(
          onPressed: () async {
            Navigator.of(context).pop();
            if (p.isCustom) {
              final picked = await showDatePicker(
                context: context,
                initialDate: _quickDue,
                firstDate: today,
                lastDate: DateTime(now.year + 5, 12, 31),
              );
              if (picked != null && mounted) {
                setState(() => _quickDue = DateTime(
                      picked.year,
                      picked.month,
                      picked.day,
                      _quickDue.hour,
                      _quickDue.minute,
                    ));
              }
            } else {
              setState(() => _quickDue = DateTime(
                    p.date.year,
                    p.date.month,
                    p.date.day,
                    _quickDue.hour,
                    _quickDue.minute,
                  ));
            }
          },
          child: Text(p.label),
        ));
    showDialog<void>(
      context: context,
      builder: (_) => SimpleDialog(
        title: Text(t?.tr('pick_date') ?? '选择日期'),
        children: rendered.toList(),
      ),
    );
  }

  Future<void> _showQuickAddSheet() async {
    final scheme = Theme.of(context).colorScheme;
    final t = AppLocalizations.of(context);
    final nameCtrl = TextEditingController(text: _quickCtrl.text.trim());
    DateTime date = _quickDue;
    TimeOfDay time = TimeOfDay(hour: _quickDue.hour, minute: _quickDue.minute);
    Importance importance = _quickImportance;
    bool remind = false;

    final created = await showModalBottomSheet<Task>(
      context: context,
      isScrollControlled: true,
      backgroundColor: scheme.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          final subLocal = AppLocalizations.of(ctx);
          return Padding(
            padding: EdgeInsets.fromLTRB(
              20, 12, 20, MediaQuery.of(ctx).viewInsets.bottom + 24,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  subLocal?.tr('bs_title') ?? '高级新增',
                  style: Theme.of(ctx).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: nameCtrl,
                  maxLength: 30,
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  decoration: InputDecoration(
                    labelText: subLocal?.tr('name') ?? '名称',
                    border: const OutlineInputBorder(),
                    counterText: '',
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      flex: 115,
                      child: InkWell(
                        onTap: () async {
                          final now = DateTime.now();
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: date,
                            firstDate: DateTime(now.year - 1),
                            lastDate: DateTime(now.year + 5, 12, 31),
                          );
                          if (picked != null) setSheet(() => date = picked);
                        },
                        borderRadius: BorderRadius.circular(4),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText:
                                subLocal?.tr('due_date') ?? '截止日期',
                            border: const OutlineInputBorder(),
                            suffixIcon: const Icon(
                                Icons.calendar_today_outlined, size: 18),
                          ),
                          child: Text(
                            '${two(date.year)}/${two(date.month)}/${two(date.day)}',
                            style: TextStyle(
                                fontSize: 16, color: scheme.onSurface),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 100,
                      child: InkWell(
                        onTap: () async {
                          final picked = await showTimePicker(
                            context: ctx,
                            initialTime: time,
                            initialEntryMode: TimePickerEntryMode.inputOnly,
                            builder: (_, child) => MediaQuery(
                              data: MediaQuery.of(ctx)
                                  .copyWith(alwaysUse24HourFormat: true),
                              child: child!,
                            ),
                          );
                          if (picked != null) setSheet(() => time = picked);
                        },
                        borderRadius: BorderRadius.circular(4),
                        child: InputDecorator(
                          decoration: InputDecoration(
                            labelText:
                                subLocal?.tr('due_time') ?? '截止时间',
                            border: const OutlineInputBorder(),
                            suffixIcon:
                                const Icon(Icons.schedule, size: 18),
                          ),
                          child: Text(
                            '${two(time.hour)}:${two(time.minute)}',
                            style: TextStyle(
                                fontSize: 16, color: scheme.onSurface),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<Importance>(
                  initialValue: importance,
                  decoration: InputDecoration(
                    labelText: subLocal?.tr('importance') ?? '重要度',
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    DropdownMenuItem(
                        value: Importance.normal,
                        child:
                            Text(subLocal?.tr('imp_normal') ?? '一般')),
                    DropdownMenuItem(
                        value: Importance.extreme,
                        child:
                            Text(subLocal?.tr('imp_extreme') ?? '极其')),
                  ],
                  onChanged: (v) =>
                      setSheet(() => importance = v ?? Importance.normal),
                ),
                const SizedBox(height: 12),
                SwitchListTile.adaptive(
                  title: Text(subLocal?.tr('enable_remind') ?? '开启提醒'),
                  contentPadding: EdgeInsets.zero,
                  value: remind,
                  onChanged: (v) => setSheet(() => remind = v),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 48,
                  child: FilledButton(
                    onPressed: () {
                      final name = nameCtrl.text.trim();
                      if (name.isEmpty) {
                        _snack(subLocal?.tr('err_enter_name') ??
                            '请输入待办名称');
                        return;
                      }
                      final due = DateTime(
                          date.year, date.month, date.day, time.hour, time.minute);
                      if (!due.isAfter(DateTime.now())) {
                        _snack(subLocal?.tr('err_time_past') ??
                            '截止时间不能早于现在');
                        return;
                      }
                      Navigator.of(ctx).pop(Task(
                        id: 't${DateTime.now().microsecondsSinceEpoch}',
                        name: name,
                        due: due,
                        importance: importance,
                        remind: remind,
                        categoryId: 'study',
                      ));
                    },
                    child: Text(subLocal?.tr('save') ?? '保存'),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
    if (created != null && mounted) {
      _addTaskAnimated(created);
      setState(() {
        _quickDue = created.due;
        _quickImportance = created.importance;
      });
      _quickCtrl.clear();
      FocusScope.of(context).unfocus();
      _snack(t?.tr('added_quick',
              params: {
                'name': created.name,
                'date': dayLabel(context, created.due),
                'time': hhmm(created.due),
                'imp': t.tr(created.importance.labelKey),
              }) ??
          '已添加');
    }
  }

  void _toggle(Task task) {
    setState(() {
      task.done = !task.done;
      if (_filter != TaskFilter.all) {
        _listItems = List.of(_visible);
        _listKey = GlobalKey<AnimatedListState>();
      }
    });
    _persist();
    if (task.done) {
      cancelTaskReminder(task);
    } else {
      scheduleTaskReminder(task);
    }
  }

  Future<void> _openAdd() async {
    final created = await Navigator.of(context).push<Task>(
      MaterialPageRoute(builder: (_) => const AddPage()),
    );
    if (created == null || !mounted) return;
    final day = dayLabel(context, created.due);
    final t = AppLocalizations.of(context);
    _addTaskAnimated(created);
    _snack(t?.tr('added_ok',
            params: {
              'name': created.name,
              'date': day,
              'time': hhmm(created.due),
            }) ??
        '已添加');
  }

  Future<void> _openDetail(Task task) async {
    final deleted = await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => DetailPage(
        task: task,
        onChanged: () {
          setState(() {
            if (_filter != TaskFilter.all) {
              _listItems = List.of(_visible);
              _listKey = GlobalKey<AnimatedListState>();
            }
          });
          _persist();
          if (task.done) {
            cancelTaskReminder(task);
          } else {
            scheduleTaskReminder(task);
          }
        },
      ),
    ));
    if (deleted == true && mounted) {
      _removeTaskAnimated(task);
      final t = AppLocalizations.of(context);
      _snack(t?.tr('deleted', params: {'name': task.name}) ?? '已删除');
    }
  }

  /// 亮色 / 暗色一键切换
  void _toggleTheme() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    DueApp.setThemeMode(isDark ? ThemeMode.light : ThemeMode.dark);
  }

  void _showLanguageSheet() async {
    final picked = await showModalBottomSheet<Locale>(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainer,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        final loc = Localizations.localeOf(ctx);
        final subLocal = AppLocalizations.of(ctx);
        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Text('🇨🇳', style: TextStyle(fontSize: 22)),
                title: Text(subLocal?.tr('language_zh') ?? '简体中文'),
                trailing: loc.languageCode == 'zh'
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.of(ctx).pop(const Locale('zh', 'CN')),
              ),
              ListTile(
                leading: const Text('🇻🇳', style: TextStyle(fontSize: 22)),
                title: Text(subLocal?.tr('language_vi') ?? 'Tiếng Việt'),
                trailing: loc.languageCode == 'vi'
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.of(ctx).pop(const Locale('vi', 'VN')),
              ),
              const SizedBox(height: 16),
            ],
          ),
        );
      },
    );
    if (picked != null) {
      await DueApp.setLocale(picked);
      // 语言变化后重建提醒文案
      await rescheduleAllReminders(_tasks);
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = _visible;
    final t = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(
            tooltip: t?.tr('language') ?? '语言',
            onPressed: _showLanguageSheet,
            icon: const Icon(Icons.language),
          ),
          IconButton(
            tooltip: t?.tr('theme_toggle') ?? '亮色 / 暗色',
            onPressed: _toggleTheme,
            icon: Icon(
              Theme.of(context).brightness == Brightness.dark
                  ? Icons.light_mode
                  : Icons.dark_mode,
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'add',
        onPressed: _openAdd,
        tooltip: t?.tr('add_fab') ?? '新增待办',
        child: const Icon(Icons.add),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await Future.delayed(const Duration(milliseconds: 500));
          _snack(t?.tr('refresh_done') ?? '已刷新');
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
          children: [
            _progressCard(scheme),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextField(
                    controller: _quickCtrl,
                    focusNode: _quickFocus,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => _quickAdd(),
                    decoration: InputDecoration(
                      labelText: t?.tr('quick_label') ?? '新增待办',
                      helperText: t?.tr('quick_support') ??
                          '回车或点击"添加"即可快速创建',
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  height: 56,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _quickAdd,
                    onLongPress: _showQuickAddSheet,
                    child: FilledButton.icon(
                      onPressed: _quickAdd,
                      icon: const Icon(Icons.add, size: 18),
                      label: Text(t?.tr('add') ?? '添加'),
                    ),
                  ),
                ),
              ],
            ),
            AnimatedSlide(
              offset: _chipResetting
                  ? const Offset(0, -0.15)
                  : Offset.zero,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
              child: AnimatedOpacity(
                opacity: _chipResetting ? 0.0 : 1.0,
                duration: const Duration(milliseconds: 220),
                child: Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _quickTimeChip(scheme, focused: _quickFocused),
                      _quickImportanceChip(scheme, focused: _quickFocused),
                      _quickHintChip(scheme, focused: _quickFocused),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            SegmentedButton<TaskFilter>(
              segments: [
                ButtonSegment(
                    value: TaskFilter.all,
                    label: Text(t?.tr('filter_all') ?? '全部')),
                ButtonSegment(
                    value: TaskFilter.done,
                    label: Text(t?.tr('filter_done') ?? '已完成')),
                ButtonSegment(
                    value: TaskFilter.todo,
                    label: Text(t?.tr('filter_todo') ?? '未完成')),
              ],
              selected: {_filter},
              showSelectedIcon: true,
              expandedInsets: EdgeInsets.zero,
              onSelectionChanged: (value) => _setFilter(value.first),
            ),
            const SizedBox(height: 16),
            _focusZone(scheme),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _filter == TaskFilter.all
                        ? (t?.tr('filter_count_with_total', params: {
                              'label': _filterLabel(),
                              'count': '${visible.length}',
                              'total': '${_tasks.length}',
                            }) ??
                            '${_filterLabel()} · ${visible.length} 项 / 共 ${_tasks.length} 项')
                        : (t?.tr('filter_count', params: {
                              'label': _filterLabel(),
                              'count': '${visible.length}',
                            }) ??
                            '${_filterLabel()} · ${visible.length} 项'),
                    style: TextStyle(
                      fontSize: 14,
                      height: 20 / 14,
                      fontWeight: FontWeight.w500,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  t?.tr('sort_by') ?? '按截止时间 + 重要度排序',
                  style: TextStyle(
                    fontSize: 12,
                    height: 16 / 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.02),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: visible.isEmpty
                  ? _emptyState(scheme)
                  : AnimatedList(
                      key: _listKey,
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      initialItemCount: _listItems.length,
                      itemBuilder: (context, index, animation) {
                        if (index >= _listItems.length) {
                          return const SizedBox.shrink();
                        }
                        return _animatedItem(_listItems[index], animation);
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyState(ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    final msg = switch (_filter) {
      TaskFilter.all => t?.tr('empty_all') ?? '还没有任务',
      TaskFilter.done => t?.tr('empty_done') ?? '还没有已完成的任务',
      TaskFilter.todo => t?.tr('empty_todo') ?? '太棒了，全部任务都完成了',
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 48),
      child: Column(
        children: [
          Icon(Icons.inbox_outlined, size: 48, color: scheme.outline),
          const SizedBox(height: 12),
          Text(
            msg,
            style: TextStyle(fontSize: 14, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  /* -------- 进度卡片（crossfade 三张猫图） -------- */

  Widget _progressCard(ColorScheme scheme) {
    final pct = (_progress * 100).round();
    double o1 = 0, o2 = 0, o3 = 0;
    if (pct <= 33) {
      o1 = 1.0;
      o2 = pct / 33;
    } else if (pct <= 99) {
      o1 = math.max(0.0, 1 - (pct - 33) / 33);
      o2 = 1.0;
      o3 = math.max(0.0, (pct - 70) / 29);
    } else {
      o3 = 1.0;
    }
    final t = AppLocalizations.of(context);

    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: SizedBox(
        height: 160,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.asset(
              'assets/cat-lazy.jpg',
              fit: BoxFit.cover,
              opacity: AlwaysStoppedAnimation(o1),
            ),
            Image.asset(
              'assets/cat-half.jpg',
              fit: BoxFit.cover,
              opacity: AlwaysStoppedAnimation(o2),
            ),
            Image.asset(
              'assets/cat-party.jpg',
              fit: BoxFit.cover,
              opacity: AlwaysStoppedAnimation(o3),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x00000000),
                    Color(0x6B000000),
                    Color(0xD1000000),
                  ],
                  stops: [0.18, 0.58, 1.0],
                ),
              ),
            ),
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    Color(0x4D000000),
                    Color(0x00000000),
                  ],
                  stops: [0.0, 0.62],
                ),
              ),
            ),
            Positioned(
              left: 16,
              right: 16,
              bottom: 14,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          heroDate(context),
                          style: const TextStyle(
                            fontSize: 12,
                            height: 16 / 12,
                            letterSpacing: 0.5,
                            color: Colors.white,
                            shadows: [
                              Shadow(
                                color: Colors.black54,
                                blurRadius: 4,
                                offset: Offset(0, 1),
                              )
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          t?.tr('hero_title') ?? '今天也要加油鸭',
                          style: const TextStyle(
                            fontSize: 20,
                            height: 26 / 20,
                            fontWeight: FontWeight.w500,
                            color: Colors.white,
                            shadows: [
                              Shadow(
                                color: Colors.black45,
                                blurRadius: 4,
                                offset: Offset(0, 1),
                              )
                            ],
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          t?.tr('progress_format',
                                  params: {
                                    'done': '$_doneCount',
                                    'total': '${_tasks.length}',
                                  }) ??
                              '已完成 $_doneCount / ${_tasks.length} 项',
                          style: const TextStyle(
                            fontSize: 12,
                            height: 16 / 12,
                            color: Colors.white,
                          ),
                        ),
                        if (_quote != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            _quote!.author == null
                                ? '「${_quote!.text}」'
                                : '「${_quote!.text}」· ${_quote!.author}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 11,
                              height: 15 / 11,
                              fontStyle: FontStyle.italic,
                              color: Color(0xCCFFFFFF),
                              shadows: [
                                Shadow(
                                  color: Colors.black54,
                                  blurRadius: 4,
                                  offset: Offset(0, 1),
                                )
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  _progressRing(_progress),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _progressRing(double value) {
    return SizedBox(
      width: 56,
      height: 56,
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0, end: value),
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic,
        builder: (context, animated, _) => CustomPaint(
          painter: _RingPainter(animated),
          child: Center(
            child: Text(
              '${(animated * 100).round()}%',
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
  }

  /* -------- 今日聚焦 -------- */

  Widget _focusZone(ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    final allTodo = _tasks.where((t) => !t.done).toList();
    allTodo.sort((a, b) {
      final byDue = a.due.compareTo(b.due);
      if (byDue != 0) return byDue;
      return _impRank(b.importance).compareTo(_impRank(a.importance));
    });
    final urgent = allTodo.take(2).toList();

    if (allTodo.isEmpty) {
      return _celebrateCard(scheme);
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 8),
          child: Row(
            children: [
              Text(
                t?.tr('today_section') ?? '今日待办',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        ...urgent.map((task) => _focusCard(task, scheme)),
        if (allTodo.length > 2)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Material(
              color: scheme.surfaceContainer,
              borderRadius: BorderRadius.circular(12),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _setFilter(TaskFilter.todo),
                child: Container(
                  height: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      Text(
                        t?.tr('focus_more',
                                params: {'n': '${allTodo.length - 2}'}) ??
                            '还有 ${allTodo.length - 2} 条未完成',
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const Spacer(),
                      Icon(Icons.chevron_right,
                          size: 18, color: scheme.onSurfaceVariant),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _celebrateCard(ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: const LinearGradient(
            colors: [Color(0xFF34D399), Color(0xFF10B981)]),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          onTap: _openAdd,
          borderRadius: BorderRadius.circular(16),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                const Text('🎉', style: TextStyle(fontSize: 28)),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t?.tr('celebrate_title') ?? '全部完成',
                        style: const TextStyle(
                            color: Color(0xFF0B3D2E),
                            fontSize: 12,
                            fontWeight: FontWeight.w600),
                      ),
                      Text(
                        t?.tr('celebrate_desc') ?? '今日所有待办已完成',
                        style: const TextStyle(
                            color: Color(0xFF0B3D2E),
                            fontSize: 15,
                            fontWeight: FontWeight.w600),
                      ),
                      Text(
                        t?.tr('celebrate_hint') ?? '点击右下角 + 添加新的待办',
                        style: const TextStyle(
                            color: Color(0xFF0B3D2E), fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _focusCard(Task task, ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    final cat = categoryById(task.categoryId);
    final hoursLeft = task.due.difference(DateTime.now()).inHours;
    final urgencyLabel = hoursLeft < 0
        ? (t?.tr('urgent_overdue') ?? '已逾期')
        : hoursLeft <= 2
            ? (t?.tr('urgent_soon') ?? '🔴 即将截止')
            : hoursLeft <= 12
                ? (t?.tr('urgent_today') ?? '🟡 今日待办')
                : (t?.tr('urgent_plan') ?? '🔵 计划中');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: scheme.primaryContainer,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDetail(task),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Row(
              children: [
                // 独立勾选框（不触发卡片点击）
                GestureDetector(
                  onTap: () => _toggle(task),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOutBack,
                    width: 24,
                    height: 24,
                    decoration: BoxDecoration(
                      color: task.done
                          ? scheme.primary
                          : Colors.transparent,
                      border: Border.all(
                        color:
                            task.done ? scheme.primary : scheme.outline,
                        width: 2,
                      ),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: task.done
                        ? Icon(Icons.check,
                            size: 16, color: scheme.onPrimary)
                        : null,
                  ),
                ),
                const SizedBox(width: 12),
                Text(cat.emoji, style: const TextStyle(fontSize: 28)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$urgencyLabel · ${cat.label(t)}',
                        style: TextStyle(
                          fontSize: 11,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 220),
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: task.done
                              ? scheme.onSurfaceVariant
                              : scheme.onPrimaryContainer,
                          decoration: task.done
                              ? TextDecoration.lineThrough
                              : null,
                          decorationColor: scheme.onSurfaceVariant,
                        ),
                        child: Text(
                          task.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${dayLabel(context, task.due)} ${hhmm(task.due)} · ${t?.tr(task.importance.labelKey) ?? task.importance.labelKey}',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onPrimaryContainer.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /* -------- 普通任务卡片 -------- */

  Widget _taskCard(Task task) {
    final scheme = Theme.of(context).colorScheme;
    final cat = categoryById(task.categoryId);
    final t = AppLocalizations.of(context);

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: cat.color, width: 3)),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Material(
        color: task.done
            ? scheme.surfaceContainerLowest
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openDetail(task),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(15, 12, 6, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Text(cat.emoji,
                    style: const TextStyle(fontSize: 20)),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 220),
                        style: TextStyle(
                          fontSize: 16,
                          height: 24 / 16,
                          color: task.done
                              ? scheme.onSurfaceVariant
                              : scheme.onSurface,
                          decoration: task.done
                              ? TextDecoration.lineThrough
                              : null,
                          decorationColor: scheme.onSurfaceVariant,
                        ),
                        child: Text(
                          task.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _timeChip(task, scheme),
                          _importanceChip(task, scheme),
                          _categoryChip(task, scheme, cat),
                        ],
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => _toggle(task),
                  tooltip: task.done
                      ? (t?.tr('mark_undone') ?? '撤销完成')
                      : (t?.tr('mark_done') ?? '标记为已完成'),
                  icon: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    transitionBuilder: (child, animation) => ScaleTransition(
                      scale: animation,
                      child: FadeTransition(opacity: animation, child: child),
                    ),
                    child: Icon(
                      task.done
                          ? Icons.check_circle
                          : Icons.radio_button_unchecked,
                      key: ValueKey(task.done),
                      size: 24,
                      color:
                          task.done ? scheme.primary : scheme.outline,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _timeChip(Task task, ColorScheme scheme) {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.schedule, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 4),
          Text(
            '${dayLabel(context, task.due)} ${hhmm(task.due)}',
            style: TextStyle(
              fontSize: 12,
              height: 16 / 12,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _importanceChip(Task task, ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    final Color background;
    final Color foreground;
    if (task.done) {
      background = scheme.surfaceContainerHighest;
      foreground = scheme.onSurfaceVariant;
    } else if (task.importance == Importance.extreme) {
      background = scheme.errorContainer;
      foreground = scheme.onErrorContainer;
    } else {
      background = scheme.secondaryContainer;
      foreground = scheme.onSecondaryContainer;
    }

    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.flag_outlined, size: 14, color: foreground),
          const SizedBox(width: 4),
          Text(
            t?.tr(task.importance.labelKey) ?? task.importance.labelKey,
            style: TextStyle(fontSize: 12, height: 16 / 12, color: foreground),
          ),
        ],
      ),
    );
  }

  Widget _categoryChip(Task task, ColorScheme scheme, TaskCategory cat) {
    final t = AppLocalizations.of(context);
    final bg = cat.color.withValues(alpha: 0.15);
    return Container(
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: task.done
            ? scheme.surfaceContainerHighest
            : bg,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(
        cat.label(t),
        style: TextStyle(
          fontSize: 12,
          color: task.done
              ? scheme.onSurfaceVariant
              : cat.color,
          height: 18 / 12,
        ),
      ),
    );
  }

  /* -------- 快捷 Chip -------- */

  Widget _quickTimeChip(ColorScheme scheme, {required bool focused}) {
    final bg = focused ? scheme.surfaceContainerHighest : Colors.transparent;
    final fg = focused
        ? scheme.onSurfaceVariant
        : scheme.onSurfaceVariant.withValues(alpha: 0.85);
    return GestureDetector(
      onTap: _pickQuickTime,
      onLongPress: _pickQuickDate,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: focused ? 32 : 26,
        padding: EdgeInsets.symmetric(horizontal: focused ? 12 : 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(focused ? 16 : 13),
          boxShadow: focused
              ? const [
                  BoxShadow(
                      color: Color(0x14000000),
                      blurRadius: 2,
                      offset: Offset(0, 1))
                ]
              : null,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.schedule, size: 16, color: fg),
          const SizedBox(width: 5),
          Text(
            '${dayLabel(context, _quickDue)} ${hhmm(_quickDue)}',
            style: TextStyle(
                fontSize: focused ? 14 : 13, color: fg, height: 1.2),
          ),
        ]),
      ),
    );
  }

  Widget _quickImportanceChip(ColorScheme scheme, {required bool focused}) {
    final t = AppLocalizations.of(context);
    final extreme = _quickImportance == Importance.extreme;
    final bg = extreme
        ? (focused ? scheme.errorContainer : Colors.transparent)
        : (focused ? scheme.secondaryContainer : Colors.transparent);
    final fg = extreme
        ? (focused
            ? scheme.onErrorContainer
            : scheme.onSurfaceVariant.withValues(alpha: 0.85))
        : (focused
            ? scheme.onSecondaryContainer
            : scheme.onSurfaceVariant.withValues(alpha: 0.85));
    return GestureDetector(
      onTap: () => setState(() => _quickImportance =
          extreme ? Importance.normal : Importance.extreme),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        height: focused ? 32 : 26,
        padding: EdgeInsets.symmetric(horizontal: focused ? 12 : 10),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(focused ? 16 : 13),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(
              extreme ? Icons.flag : Icons.flag_outlined,
              size: 16,
              color: fg),
          const SizedBox(width: 5),
          Text(
            t?.tr(_quickImportance.labelKey) ?? _quickImportance.labelKey,
            style: TextStyle(
                fontSize: focused ? 14 : 13, color: fg, height: 1.2),
          ),
        ]),
      ),
    );
  }

  Widget _quickHintChip(ColorScheme scheme, {required bool focused}) {
    final t = AppLocalizations.of(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 150),
      height: focused ? 32 : 26,
      padding: EdgeInsets.symmetric(horizontal: focused ? 10 : 8),
      decoration: BoxDecoration(
        color: focused
            ? scheme.surfaceContainerHigh.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(Icons.touch_app_outlined,
              size: 14,
              color: scheme.onSurfaceVariant.withValues(alpha: focused ? 0.6 : 0.5)),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              t?.tr('quick_hint') ?? '长按时间改日期 · 长按添加高级',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 12,
                  height: 16 / 12,
                  color: scheme.onSurfaceVariant.withValues(alpha: focused ? 0.9 : 0.75)),
            ),
          ),
        ],
      ),
    );
  }
}

class _DatePreset {
  const _DatePreset(this.label, this.date, {this.isCustom = false});
  final String label;
  final DateTime date;
  final bool isCustom;
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.value);

  final double value;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.width / 2 - 2;

    final track = Paint()
      ..color = Colors.white.withValues(alpha: 0.28)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4;
    canvas.drawCircle(center, radius, track);

    final arc = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * value.clamp(0.0, 1.0),
      false,
      arc,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) => oldDelegate.value != value;
}

/* ------------------------------ 详情页 ------------------------------ */

class DetailPage extends StatefulWidget {
  const DetailPage(
      {super.key, required this.task, required this.onChanged});

  final Task task;
  final VoidCallback onChanged;

  @override
  State<DetailPage> createState() => _DetailPageState();
}

class _DetailPageState extends State<DetailPage> {
  void _toggle() {
    setState(() => widget.task.done = !widget.task.done);
    widget.onChanged();
  }

  Future<void> _delete() async {
    final t = AppLocalizations.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t?.tr('delete_q') ?? '删除待办？'),
        content: Text(t?.tr('delete_desc',
                params: {'name': widget.task.name}) ??
            '「${widget.task.name}」删除后无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(t?.tr('cancel') ?? '取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(t?.tr('delete') ?? '删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final scheme = Theme.of(context).colorScheme;
    final cat = categoryById(task.categoryId);
    final t = AppLocalizations.of(context);
    final stateDone = task.done
        ? (t?.tr('done_state') ?? '已完成')
        : (t?.tr('todo_state') ?? '未完成');

    return Scaffold(
      appBar: AppBar(title: Text(t?.tr('detail_title') ?? '待办详情')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Hero(
                tag: 'task-${task.id}',
                child: Container(
                  width: 96,
                  height: 96,
                  decoration: BoxDecoration(
                    color: cat.color.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(28),
                  ),
                  child: Center(
                      child: Text(cat.emoji,
                          style: const TextStyle(fontSize: 48))),
                ),
              ),
              const SizedBox(width: 20),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      task.name,
                      style: TextStyle(
                        fontSize: 22,
                        height: 28 / 22,
                        color: scheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      t?.tr('deadline_label_format',
                              params: {
                                'day': dayLabel(context, task.due),
                                'state': stateDone,
                              }) ??
                          '${dayLabel(context, task.due)}截止 · $stateDone',
                      style: TextStyle(
                        fontSize: 14,
                        height: 20 / 14,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 24),
          Card(
            elevation: 0,
            color: scheme.surfaceContainerLow,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Column(
              children: [
                _infoRow(context, t?.tr('due_time') ?? '截止时间',
                    '${dateStr(task.due)} ${hhmm(task.due)}（${dayLabel(context, task.due)}）'),
                const Divider(height: 1, indent: 16, endIndent: 16),
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Row(
                    children: [
                      Text(t?.tr('importance') ?? '重要度',
                          style: _valueStyle(scheme)),
                      const Spacer(),
                      Container(
                        height: 28,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        decoration: BoxDecoration(
                          color: task.importance == Importance.extreme
                              ? scheme.errorContainer
                              : scheme.secondaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          t?.tr(task.importance.labelKey) ??
                              task.importance.labelKey,
                          style: TextStyle(
                            fontSize: 14,
                            color: task.importance == Importance.extreme
                                ? scheme.onErrorContainer
                                : scheme.onSecondaryContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1, indent: 16, endIndent: 16),
                _infoRow(context, t?.tr('remind') ?? '提醒',
                    task.remind
                        ? (t?.tr('remind_on') ?? '已开启')
                        : (t?.tr('remind_off') ?? '未开启')),
                const Divider(height: 1, indent: 16, endIndent: 16),
                _infoRow(context, t?.tr('status') ?? '状态', stateDone),
              ],
            ),
          ),
          const SizedBox(height: 24),
          SizedBox(
            height: 48,
            child: FilledButton(
              onPressed: _toggle,
              child: Text(task.done
                  ? (t?.tr('mark_undone') ?? '撤销完成')
                  : (t?.tr('mark_done') ?? '标记为已完成')),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 48,
            child: OutlinedButton.icon(
              onPressed: _delete,
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(t?.tr('delete') ?? '删除待办'),
              style: OutlinedButton.styleFrom(
                foregroundColor: scheme.error,
                side: BorderSide(color: scheme.outlineVariant),
              ),
            ),
          ),
        ],
      ),
    );
  }

  TextStyle _valueStyle(ColorScheme scheme) => TextStyle(
        fontSize: 14,
        height: 20 / 14,
        color: scheme.onSurface,
      );

  Widget _infoRow(BuildContext context, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        children: [
          Text(label, style: _valueStyle(scheme)),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16,
                height: 24 / 16,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/* ------------------------------ 新增页 ------------------------------ */

class AddPage extends StatefulWidget {
  const AddPage({super.key});

  @override
  State<AddPage> createState() => _AddPageState();
}

class _AddPageState extends State<AddPage> {
  final TextEditingController _nameCtrl = TextEditingController();
  late DateTime _date = DateTime.now();
  TimeOfDay _time = const TimeOfDay(hour: 22, minute: 0);
  Importance _importance = Importance.normal;
  bool _remind = false;
  String? _nameError;
  String? _timeError;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final t = AppLocalizations.of(context);
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5, 12, 31),
      helpText: t?.tr('pick_date') ?? '选择截止日期',
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        _timeError = null;
      });
    }
  }

  Future<void> _pickTime() async {
    final t = AppLocalizations.of(context);
    final picked = await showTimePicker(
      context: context,
      initialTime: _time,
      initialEntryMode: TimePickerEntryMode.inputOnly,
      helpText: t?.tr('pick_deadline') ?? '选择截止时间',
      builder: (_, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null) {
      setState(() {
        _time = picked;
        _timeError = null;
      });
    }
  }

  void _save() {
    final name = _nameCtrl.text.trim();
    final t = AppLocalizations.of(context);
    setState(() =>
        _nameError = name.isEmpty ? (t?.tr('err_enter_name') ?? '请输入待办名称') : null);
    if (_nameError != null) return;

    final due = DateTime(_date.year, _date.month, _date.day, _time.hour, _time.minute);
    if (!due.isAfter(DateTime.now())) {
      setState(() => _timeError =
          t?.tr('err_time_past') ?? '截止时间不能早于现在');
      return;
    }
    Navigator.of(context).pop(Task(
      id: 't${DateTime.now().microsecondsSinceEpoch}',
      name: name,
      due: due,
      importance: _importance,
      remind: _remind,
      categoryId: 'study',
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final t = AppLocalizations.of(context);

    return Scaffold(
      appBar:
          AppBar(title: Text(t?.tr('add_title') ?? '新增待办')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _nameCtrl,
            maxLength: 30,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: t?.tr('name') ?? '名称',
              helperText: t?.tr('name_support') ?? '为待办取一个清晰的名称',
              errorText: _nameError,
              counterText: '',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 115, child: _dateField(scheme)),
              const SizedBox(width: 8),
              Expanded(flex: 100, child: _timeField(scheme)),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            t?.tr('time_support') ?? '可自由选择日期与时间，默认今天 22:00',
            style: TextStyle(
                fontSize: 12,
                height: 16 / 12,
                color: scheme.onSurfaceVariant),
          ),
          if (_timeError != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                _timeError!,
                style: TextStyle(fontSize: 12, color: scheme.error),
              ),
            ),
          const SizedBox(height: 16),
          DropdownButtonFormField<Importance>(
            initialValue: _importance,
            decoration: InputDecoration(
              labelText: t?.tr('importance') ?? '重要度',
              border: const OutlineInputBorder(),
            ),
            items: [
              DropdownMenuItem(
                  value: Importance.normal,
                  child: Text(t?.tr('imp_normal') ?? '一般')),
              DropdownMenuItem(
                  value: Importance.extreme,
                  child: Text(t?.tr('imp_extreme') ?? '极其')),
            ],
            onChanged: (v) =>
                setState(() => _importance = v ?? Importance.normal),
          ),
          const SizedBox(height: 16),
          Card(
            elevation: 0,
            color: scheme.surfaceContainerLow,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: SwitchListTile(
              title: Text(t?.tr('remind_q') ?? '是否开启提醒'),
              subtitle: Text((t?.tr('current_colon') ?? '当前：') +
                  (_remind
                      ? (t?.tr('yes') ?? '是')
                      : (t?.tr('no') ?? '否'))),
              value: _remind,
              onChanged: (value) => setState(() => _remind = value),
            ),
          ),
          const SizedBox(height: 28),
          SizedBox(
            height: 48,
            child: FilledButton(onPressed: _save, child: Text(t?.tr('save') ?? '保存')),
          ),
          const SizedBox(height: 12),
          Center(
            child: Text(
              t?.tr('save_hint') ?? '保存后按截止时间与重要度自动排序',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dateField(ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    return InkWell(
      onTap: _pickDate,
      borderRadius: BorderRadius.circular(4),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: t?.tr('due_date') ?? '截止日期',
          border: const OutlineInputBorder(),
          suffixIcon:
              const Icon(Icons.calendar_today_outlined, size: 18),
        ),
        child: Text(
          '${_date.year}/${two(_date.month)}/${two(_date.day)}',
          style: TextStyle(fontSize: 16, color: scheme.onSurface),
        ),
      ),
    );
  }

  Widget _timeField(ColorScheme scheme) {
    final t = AppLocalizations.of(context);
    return InkWell(
      onTap: _pickTime,
      borderRadius: BorderRadius.circular(4),
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: t?.tr('due_time') ?? '截止时间',
          border: const OutlineInputBorder(),
          suffixIcon: const Icon(Icons.schedule, size: 18),
        ),
        child: Text(
          '${two(_time.hour)}:${two(_time.minute)}',
          style: TextStyle(fontSize: 16, color: scheme.onSurface),
        ),
      ),
    );
  }
}

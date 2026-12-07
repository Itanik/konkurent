import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/app_state.dart';
import '../providers/app_state_provider.dart';
import '../providers/recognition_queue_provider.dart';
import '../providers/services.dart';
import '../providers/session_provider.dart';
import '../providers/table_layout_provider.dart';
import '../providers/zoom_provider.dart';
import '../services/app_config_service.dart';
import '../services/best_offer.dart';
import 'app_toolbar.dart';
import 'comparison_table/comparison_table.dart';
import 'dialogs/invoice_merge_dialog.dart';
import 'dialogs/new_session_dialog.dart';
import 'dialogs/session_confirm_dialog.dart';
import 'recognition/recognition_queue_panel.dart';
import 'zoom_scope.dart';

const _typeGroups = [
  XTypeGroup(
    label: 'Счета и таблицы',
    extensions: ['pdf', 'xlsx', 'xls', 'docx'],
  ),
];

class KonkurentApp extends StatelessWidget {
  const KonkurentApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Конкурентная таблица',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1565C0)),
      ),
      builder: (context, child) =>
          ZoomScope(child: child ?? const SizedBox.shrink()),
      home: const AppShell(),
    );
  }
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  final GlobalKey<ScaffoldMessengerState> _messengerKey =
      GlobalKey<ScaffoldMessengerState>();

  bool _dragging = false;
  Timer? _saveDebounce;
  late final AppLifecycleListener _lifecycle;
  late final RecognitionQueueNotifier _queue;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onExitRequested: _onExitRequested);
    // Диалоговые решения очереди (слияние счетов / открытие сессии) требуют
    // контекст — нотифаер получает их через этот шов, а не через Provider
    // (вложенный ProviderScope создал бы второй экземпляр нотифаера).
    _queue = ref.read(recognitionQueueProvider.notifier);
    _queue.interactions = _ShellQueueInteractions(this);
    ref.listenManual(appStateProvider, (previous, next) => _scheduleSave());
    ref.listenManual(zoomProvider,
        (previous, next) => ref.read(storageServiceProvider).saveZoom(next));
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadInitial());
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    _queue.interactions = null;
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    final storage = ref.read(storageServiceProvider);
    final saved = await storage.load();
    if (saved != null && mounted) {
      // Восстановленная сессия = несохранённые изменения, поэтому базовую
      // сигнатуру не трогаем (clean = null) — она продолжит сохраняться.
      ref.read(appStateProvider.notifier).replaceState(saved);
    }
    final zoom = await storage.loadZoom();
    if (zoom != null && mounted) {
      ref.read(zoomProvider.notifier).set(zoom);
    }
  }

  void _scheduleSave() {
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 500), _persist);
  }

  /// Сохраняет сессию только при несохранённых изменениях, иначе удаляет её.
  void _persist() {
    if (!mounted) return;
    final storage = ref.read(storageServiceProvider);
    if (ref.read(isDirtyProvider)) {
      storage.save(ref.read(appStateProvider));
    } else {
      storage.clear();
    }
  }

  void _markClean() {
    ref
        .read(cleanSignatureProvider.notifier)
        .markClean(stateSignature(ref.read(appStateProvider)));
  }

  Future<AppExitResponse> _onExitRequested() async {
    _saveDebounce?.cancel();
    final storage = ref.read(storageServiceProvider);
    if (ref.read(isDirtyProvider)) {
      await storage.save(ref.read(appStateProvider));
    } else {
      await storage.clear();
    }
    return AppExitResponse.exit;
  }

  Future<void> _onNewSession() async {
    if (ref.read(isDirtyProvider)) {
      final confirmed = await confirmNewSession(context);
      if (!confirmed || !mounted) return;
    }
    ref.read(appStateProvider.notifier).reset();
    _markClean();
    await ref.read(storageServiceProvider).clear();
    _snack('Новая сессия');
  }

  void _snack(String message) {
    _messengerKey.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _open() async {
    final files = await openFiles(acceptedTypeGroups: _typeGroups);
    if (files.isEmpty) return;
    _queue.enqueue(files.map((f) => f.path).toList());
  }

  Future<bool> _save() async {
    final state = ref.read(appStateProvider);
    if (state.suppliers.isEmpty && state.requestItems.isEmpty) {
      _snack('Нечего сохранять');
      return false;
    }
    final location = await getSaveLocation(
      suggestedName: _suggestedName(state),
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Excel', extensions: ['xlsx']),
      ],
    );
    if (location == null) return false;

    // Лучшие варианты закупки: движок запишет их строками под итогом
    // (название варианта + =SUM по выигравшим ячейкам сумм).
    final config = ref.read(appConfigProvider).value;
    final variants = bestProcurementVariants(state,
        vat: config?.vatRate ?? 0.22,
        maxSuppliers: config?.maxSuppliers ?? 3);
    final layout = ref.read(tableLayoutProvider);
    const excelDataStart = 5; // строки 1-4: заявка/ИНН/файлы/заголовки
    const blockStart = 5; // первая колонка блока поставщика
    const blockSize = 6; // Предложено..Сумма с НДС
    final bestVariants = <Map<String, dynamic>>[];
    for (final v in variants) {
      final cells = <List<int>>[];
      v.picks.forEach((itemIdx, supplierIdx) {
        final g = layout.groups[itemIdx];
        final s = state.suppliers[supplierIdx];
        final linked = s.offers
            .where((o) => o.linkedRequestItemId == g.item.id)
            .toList();
        for (var j = 0; j < linked.length; j++) {
          final r = g.firstRow + (linked.length > 1 ? j : 0);
          final col = blockStart + blockSize * supplierIdx + blockSize - 1;
          cells.add([col, excelDataStart + r]);
        }
      });
      bestVariants.add({
        'label': '${v.label}${v.coverageSuffix}',
        'cells': cells,
      });
    }

    final outcome = await ref
        .read(fileEngineProvider)
        .export(state, location.path, bestVariants: bestVariants);
    if (outcome.ok) {
      _markClean();
      await ref.read(storageServiceProvider).clear();
      _snack('Сохранено: ${outcome.path}');
      return true;
    }
    _snack('Ошибка сохранения: ${outcome.error}');
    return false;
  }

  String _suggestedName(AppState state) {
    final base = state.requestName.trim().isEmpty
        ? 'конкурент'
        : 'конкурент ${state.requestName.trim()}';
    return '$base.xlsx';
  }

  @override
  Widget build(BuildContext context) {
    final zoom = ref.watch(zoomProvider);
    return ScaffoldMessenger(
      key: _messengerKey,
      child: Scaffold(
        appBar: AppToolbar(
          scale: zoom,
          onOpen: _open,
          onSave: _save,
          onNewSession: _onNewSession,
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: DropTarget(
                onDragEntered: (_) => setState(() => _dragging = true),
                onDragExited: (_) => setState(() => _dragging = false),
                onDragDone: (details) {
                  setState(() => _dragging = false);
                  // Очередь принимает файлы и во время работы: они
                  // обрабатываются по завершении текущих.
                  _queue.enqueue(details.files.map((f) => f.path).toList());
                },
                child: Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: _dragging
                          ? Theme.of(context).colorScheme.primary
                          : Colors.transparent,
                      width: 3,
                    ),
                  ),
                  padding: const EdgeInsets.all(12),
                  child: const ComparisonTable(),
                ),
              ),
            ),
            const RecognitionQueuePanel(),
          ],
        ),
      ),
    );
  }
}

/// Диалоговые решения очереди распознавания: реальные Material-диалоги
/// поверх состояния AppShell. Вызывается нотифаером очереди во время
/// обработки файла; очередь в это время стоит и ждёт ответа.
class _ShellQueueInteractions implements QueueInteractions {
  _ShellQueueInteractions(this._shell);

  final _AppShellState _shell;

  @override
  Future<InvoiceMergeChoice?> resolveMerge(String supplierName) {
    if (!_shell.mounted) return Future.value(null);
    return showInvoiceMergeDialog(_shell.context, supplierName);
  }

  @override
  Future<bool> resolveSessionOpen(String fileName) async {
    if (!_shell.mounted) return false;
    final choice = await showOpenSessionDialog(_shell.context);
    if (!_shell.mounted || choice == OpenSessionChoice.cancel) return false;
    if (choice == OpenSessionChoice.saveThenOpen) {
      // Сохранение выполняет AppShell (нужны диалог и провайдеры);
      // неудача сохранения — файл не открываем.
      if (!await _shell._save()) return false;
    }
    return true;
  }
}
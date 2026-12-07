import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../models/app_state.dart';
import '../models/recognition_task.dart';
import '../services/app_config_service.dart';
import '../services/python_bridge.dart';
import '../services/supplier_db.dart';
import '../ui/constants.dart';
import '../ui/dialogs/invoice_merge_dialog.dart';
import 'app_state_provider.dart';
import 'services.dart';
import 'session_provider.dart';

/// Ответы, требующие диалога с пользователем. AppShell привязывает
/// реализацию к нотифаеру (`RecognitionQueueNotifier.interactions`) в
/// initState; тесты подставляют фейк или оставляют null — тогда конфликтный
/// файл пропускается. Обычное поле, не Provider: вложенный ProviderScope
/// создал бы второй экземпляр нотифаера рядом с корневым.
abstract class QueueInteractions {
  /// Счёт от уже известного поставщика с пересечением позиций.
  /// null — пользователь отказался, файл пропускается.
  Future<InvoiceMergeChoice?> resolveMerge(String supplierName);

  /// «Свой» xlsx поверх текущей сессии. Реализация сама выполняет
  /// сохранение при выборе «Сохранить и открыть»; true — открыть файл.
  Future<bool> resolveSessionOpen(String fileName);
}

/// Состояние очереди распознавания и панели прогресса.
class RecognitionQueueState {
  const RecognitionQueueState({
    this.tasks = const [],
    this.expanded = true,
    this.dismissed = false,
  });

  final List<RecognitionTask> tasks;

  /// Панель развёрнута (иначе компактный чип).
  final bool expanded;

  /// Панель закрыта пользователем; новая партия файлов открывает заново.
  final bool dismissed;

  bool get isRunning =>
      tasks.any((t) => t.status == RecognitionStatus.running);

  bool get hasPending =>
      tasks.any((t) => t.status == RecognitionStatus.pending);

  /// Все файлы дошли до терминального статуса (пустая очередь — не «завершена»,
  /// панель просто не видна).
  bool get isFinished => tasks.isNotEmpty && !isRunning && !hasPending;

  /// Файлов, дошедших до терминального статуса.
  int get processedCount => tasks
      .where((t) =>
          t.status != RecognitionStatus.pending &&
          t.status != RecognitionStatus.running)
      .length;

  int get doneCount =>
      tasks.where((t) => t.status == RecognitionStatus.done).length;

  int get errorCount =>
      tasks.where((t) => t.status == RecognitionStatus.error).length;

  RecognitionQueueState copyWith({
    List<RecognitionTask>? tasks,
    bool? expanded,
    bool? dismissed,
    bool clearDismissed = false,
  }) =>
      RecognitionQueueState(
        tasks: tasks ?? this.tasks,
        expanded: expanded ?? this.expanded,
        dismissed: clearDismissed ? false : (dismissed ?? this.dismissed),
      );
}

/// Последовательная очередь распознавания файлов + состояние панели
/// прогресса (нижний правый угол). Логика обработки файла переехала сюда из
/// AppShell: панель и тесты видят реальные статусы, диалоговые решения
/// приходят через [QueueInteractions]. Пофайловые SnackBar'и заменены
/// заметками [RecognitionTask.note] — вся обратная связь в панели.
class RecognitionQueueNotifier extends Notifier<RecognitionQueueState> {
  /// Диалоговые решения (см. [QueueInteractions]).
  QueueInteractions? interactions;

  bool _draining = false;

  @override
  RecognitionQueueState build() => const RecognitionQueueState();

  /// Ставит файлы в конец очереди и запускает обработку. Файлы, добавленные
  /// во время работы очереди, обрабатываются следом; новая партия после
  /// завершённой/закрытой заменяет список задач и открывает панель заново.
  void enqueue(List<String> paths) {
    if (paths.isEmpty) return;
    final keep = (state.isFinished || state.dismissed)
        ? const <RecognitionTask>[]
        : state.tasks;
    state = state.copyWith(
      tasks: [
        ...keep,
        for (final path in paths)
          RecognitionTask(id: newId(), path: path, fileName: p.basename(path)),
      ],
      expanded: true,
      clearDismissed: true,
    );
    _drain();
  }

  /// Отменить ещё не начатые файлы; текущий дорабатывает до конца.
  void cancelPending() {
    if (!state.hasPending) return;
    state = state.copyWith(tasks: [
      for (final t in state.tasks)
        if (t.status == RecognitionStatus.pending)
          t.copyWith(status: RecognitionStatus.canceled, note: 'Отменено')
        else
          t,
    ]);
  }

  void toggleExpanded() => state = state.copyWith(expanded: !state.expanded);

  /// Закрыть панель. До завершения очереди — нет-op (кнопка закрытия
  /// и так неактивна: свернуть можно всегда, закрыть — только по готовности).
  void dismiss() {
    if (!state.isFinished) return;
    state = state.copyWith(dismissed: true);
  }

  void _setStatus(String id, RecognitionStatus status) {
    state = state.copyWith(tasks: [
      for (final t in state.tasks)
        if (t.id == id) t.copyWith(status: status) else t,
    ]);
  }

  void _finish(
    String id, {
    RecognitionStatus status = RecognitionStatus.done,
    String? note,
    bool ocr = false,
  }) {
    state = state.copyWith(tasks: [
      for (final t in state.tasks)
        if (t.id == id) t.copyWith(status: status, ocr: ocr, note: note) else t,
    ]);
  }

  /// Забирает pending-задачи по одной, пока они появляются (в т.ч.
  /// добавленные в очередь во время работы). После cancelPending pending
  /// пуст — цикл завершается, когда доработает текущий файл.
  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (true) {
        RecognitionTask? next;
        for (final t in state.tasks) {
          if (t.status == RecognitionStatus.pending) {
            next = t;
            break;
          }
        }
        if (next == null) break;
        _setStatus(next.id, RecognitionStatus.running);
        try {
          await _processPath(next);
        } catch (e) {
          _finish(next.id, status: RecognitionStatus.error, note: '$e');
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _processPath(RecognitionTask task) async {
    final path = task.path;
    final fileName = task.fileName;
    final ext = p.extension(path).toLowerCase();
    if (ext == '.xlsx' || ext == '.xls' || ext == '.xlsm') {
      final outcome = await ref.read(fileEngineProvider).importFile(path);
      if (outcome.status == ImportStatus.ok && outcome.state != null) {
        final interactions = this.interactions;
        final open = interactions == null
            ? false
            : await interactions.resolveSessionOpen(fileName);
        if (!open) {
          _finish(task.id,
              status: RecognitionStatus.canceled,
              note: 'Открытие сессии отменено');
          return;
        }
        ref.read(appStateProvider.notifier).replaceState(outcome.state!);
        ref
            .read(cleanSignatureProvider.notifier)
            .markClean(stateSignature(outcome.state!));
        await ref.read(storageServiceProvider).clear();
        _finish(task.id, note: 'Сессия открыта из $fileName');
        return;
      }
      if (outcome.status == ImportStatus.error) {
        _finish(task.id,
            status: RecognitionStatus.error, note: '${outcome.error}');
        return;
      }
      // foreign → распознаём как прайс-лист
    }

    final rec = await ref.read(fileEngineProvider).recognize(
          path,
          legalFormsPath: await _legalFormsPath(),
          tesseractPath: ref.read(appConfigProvider).value?.tesseractPath,
        );
    final db = ref.read(supplierDbProvider);
    if (rec.ok && rec.supplier != null) {
      _applyRecognized(task, rec.supplier!, db);
    } else {
      _finish(task.id, status: RecognitionStatus.error, note: '${rec.error}');
    }
  }

  /// Помещает распознанный блок в таблицу (или сливает с существующим)
  /// и завершает задачу заметкой с итогом.
  void _applyRecognized(
    RecognitionTask task,
    SupplierBlock recognized,
    SupplierDb? db,
  ) async {
    final fileName = task.fileName;
    final notifier = ref.read(appStateProvider.notifier);

    // Нормализуем распознанные единицы по словарю (тн/м.п/… → т/м);
    // несопоставившиеся остаются как есть и подсвечиваются в сетке.
    final units =
        ref.read(appConfigProvider).value?.units ?? const UnitsDict({});
    var supplier = recognized.copyWith(
      offers: [
        for (final o in recognized.offers)
          o.unit.isEmpty
              ? o
              : () {
                  final n = units.normalize(o.unit);
                  return n == null ? o : o.copyWith(unit: n);
                }(),
      ],
    );

    // Память поставщиков: знакомый ИНН — автозаполнение пустых мета
    // последними значениями и названием из БД.
    if (db != null && supplier.inn != null) {
      final record = db.getByInn(supplier.inn!);
      if (record != null) {
        if (supplier.displayName.isEmpty && record.name.isNotEmpty) {
          supplier = supplier.copyWith(displayName: record.name);
        }
        var meta = supplier.meta;
        for (final row in kMetaRows) {
          if (row.key == 'comment') continue;
          if (meta.value(row.key).isEmpty) {
            final last = db.lastMeta(supplier.inn!, row.key);
            if (last != null) meta = meta.copyWithValue(row.key, last);
          }
        }
        supplier = supplier.copyWith(meta: meta);
      }
    }

    // Счёт от уже известного поставщика (совпал ИНН)?
    final existing = supplier.inn == null
        ? null
        : ref
            .read(appStateProvider)
            .suppliers
            .where((s) => s.inn == supplier.inn)
            .firstOrNull;
    if (existing == null) {
      notifier.addSupplier(supplier);
      // Позиционное сопоставление по умолчанию: счета обычно повторяют
      // порядок заявки. Излишки остаются в зоне без привязки.
      final linked = notifier.linkOffersPositionally();
      db?.upsertSupplier(inn: supplier.inn ?? '', name: supplier.displayName);
      _finish(task.id,
          ocr: supplier.ocrUsed,
          note: 'Добавлен поставщик: '
              '${supplier.displayName.isEmpty ? fileName : supplier.displayName}'
              '${linked > 0 ? ' (сопоставлено позиций: $linked)' : ''}');
      return;
    }

    if (notifier.isDuplicateInvoice(existing, supplier)) {
      _finish(task.id,
          note: 'Точный дубль счёта от ${existing.displayName} — пропущен');
      return;
    }

    if (!notifier.offersIntersect(existing, supplier)) {
      // Без пересечений — тихое слияние в тот же блок.
      notifier.mergeIntoSupplier(targetId: existing.id, incoming: supplier);
      db?.upsertSupplier(inn: supplier.inn!, name: existing.displayName);
      _finish(task.id,
          ocr: supplier.ocrUsed,
          note: 'Счёт добавлен к поставщику ${existing.displayName}');
      return;
    }

    // С пересечениями — нужно решение пользователя; очередь ждёт ответа.
    final interactions = this.interactions;
    if (interactions == null) {
      _finish(task.id,
          status: RecognitionStatus.canceled,
          note: 'Требуется решение по счёту — файл пропущен');
      return;
    }
    final choice = await interactions.resolveMerge(
        existing.displayName.isEmpty ? fileName : existing.displayName);
    if (choice == null) {
      _finish(task.id, status: RecognitionStatus.canceled, note: 'Отменено');
      return;
    }
    switch (choice) {
      case InvoiceMergeChoice.update:
        notifier.updateSupplierInvoice(
            targetId: existing.id, incoming: supplier);
        _finish(task.id,
            ocr: supplier.ocrUsed,
            note: 'Блок ${existing.displayName} обновлён из счёта');
      case InvoiceMergeChoice.alternative:
        final base = supplier.displayName.isEmpty
            ? existing.displayName
            : supplier.displayName;
        final apCount = ref
            .read(appStateProvider)
            .suppliers
            .where((s) => s.displayName.startsWith('$base (АП'))
            .length;
        final name = apCount == 0 ? '$base (АП)' : '$base (АП ${apCount + 1})';
        notifier.addSupplier(supplier.copyWith(displayName: name));
        notifier.linkOffersPositionally();
        _finish(task.id,
            ocr: supplier.ocrUsed,
            note: 'Альтернативное предложение добавлено: $name');
      case InvoiceMergeChoice.separate:
        notifier.addSupplier(supplier);
        notifier.linkOffersPositionally();
        _finish(task.id,
            ocr: supplier.ocrUsed,
            note: 'Добавлен отдельный блок: ${supplier.displayName}');
    }
    db?.upsertSupplier(inn: supplier.inn ?? '', name: supplier.displayName);
  }

  Future<String?> _legalFormsPath() async {
    try {
      return await ref.read(appConfigServiceProvider).legalFormsPath();
    } catch (_) {
      // Платформенный канал недоступен (юнит-тесты) — sidecar использует
      // свой дефолтный список юрформ.
      return null;
    }
  }
}

final recognitionQueueProvider =
    NotifierProvider<RecognitionQueueNotifier, RecognitionQueueState>(
        RecognitionQueueNotifier.new);

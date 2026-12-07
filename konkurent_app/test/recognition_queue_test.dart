import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:konkurent_app/models/app_state.dart';
import 'package:konkurent_app/models/recognition_task.dart';
import 'package:konkurent_app/providers/app_state_provider.dart';
import 'package:konkurent_app/providers/recognition_queue_provider.dart';
import 'package:konkurent_app/providers/services.dart';
import 'package:konkurent_app/providers/session_provider.dart';
import 'package:konkurent_app/services/python_bridge.dart';
import 'package:konkurent_app/services/storage_service.dart';
import 'package:konkurent_app/ui/dialogs/invoice_merge_dialog.dart';

/// Движок-заглушка: ответ на каждый путь задаётся функциями, что позволяет
/// тестировать промежуточные состояния очереди (gates через Completer).
class FakeQueueEngine implements FileEngine {
  FakeQueueEngine({
    Future<RecognizeOutcome> Function(String path)? onRecognize,
    Future<ImportOutcome> Function(String path)? onImport,
  })  : _onRecognize = onRecognize,
        _onImport = onImport;

  final Future<RecognizeOutcome> Function(String path)? _onRecognize;
  final Future<ImportOutcome> Function(String path)? _onImport;

  @override
  Future<RecognizeOutcome> recognize(String filePath,
          {String? legalFormsPath, String? tesseractPath}) =>
      _onRecognize?.call(filePath) ??
      Future.value(const RecognizeOutcome(ok: false, error: 'нет'));

  @override
  Future<ImportOutcome> importFile(String filePath) =>
      _onImport?.call(filePath) ??
      Future.value(const ImportOutcome(status: ImportStatus.foreign));

  @override
  Future<ExportOutcome> export(AppState state, String outputPath,
          {List<Map<String, dynamic>>? bestVariants}) async =>
      ExportOutcome(ok: true, path: outputPath);
}

class FakeInteractions implements QueueInteractions {
  FakeInteractions({this.mergeChoice, this.openSession = true});

  InvoiceMergeChoice? mergeChoice;
  bool openSession;
  final mergeRequests = <String>[];
  final openRequests = <String>[];

  @override
  Future<InvoiceMergeChoice?> resolveMerge(String supplierName) async {
    mergeRequests.add(supplierName);
    return mergeChoice;
  }

  @override
  Future<bool> resolveSessionOpen(String fileName) async {
    openRequests.add(fileName);
    return openSession;
  }
}

RecognizeOutcome okOutcome({
  String name = 'Ромашка',
  bool ocr = false,
  String? inn,
  List<Offer> offers = const [
    Offer(id: 'in1', itemName: 'Болт', qty: 1, sumWithVat: 100),
  ],
}) =>
    RecognizeOutcome(
      ok: true,
      supplier: SupplierBlock(
        id: newId(),
        displayName: name,
        ocrUsed: ocr,
        inn: inn,
        offers: offers,
      ),
    );

ProviderContainer makeContainer({
  FileEngine? engine,
  InMemoryStorageService? storage,
}) =>
    ProviderContainer(overrides: [
      if (engine != null) fileEngineProvider.overrideWithValue(engine),
      storageServiceProvider
          .overrideWithValue(storage ?? InMemoryStorageService()),
    ]);

/// Ждёт, пока очередь не завершится (или станет пустой).
Future<void> settle(ProviderContainer c) async {
  for (var i = 0; i < 500; i++) {
    final s = c.read(recognitionQueueProvider);
    if (s.tasks.isEmpty || s.isFinished) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Очередь не завершилась');
}

/// Ждёт, пока очередь начнёт обрабатывать файл (используется с gated-движком,
/// который гарантированно держит задачу в running до завершения гейта).
Future<void> waitRunning(ProviderContainer c) async {
  for (var i = 0; i < 500; i++) {
    if (c.read(recognitionQueueProvider).isRunning) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('Очередь не стартовала');
}

void main() {
  test('enqueue: файлы обрабатываются по очереди, статусы и заметки', () async {
    final engine = FakeQueueEngine(
        onRecognize: (path) async =>
            path.endsWith('b.pdf') ? okOutcome(name: 'Василёк') : okOutcome());
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/a.pdf', '/tmp/b.pdf']);
    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.map((t) => t.fileName).toList(), ['a.pdf', 'b.pdf']);
    expect(s.expanded, isTrue);
    expect(s.dismissed, isFalse);

    await settle(c);
    final done = c.read(recognitionQueueProvider);
    expect(done.isFinished, isTrue);
    expect(done.processedCount, 2);
    expect(done.doneCount, 2);
    expect(done.errorCount, 0);
    expect(done.tasks[0].status, RecognitionStatus.done);
    expect(done.tasks[0].note, 'Добавлен поставщик: Ромашка');
    expect(done.tasks[1].note, 'Добавлен поставщик: Василёк');
    expect(c.read(appStateProvider).suppliers, hasLength(2));
  });

  test('метка OCR приходит от исхода recognize', () async {
    final engine = FakeQueueEngine(onRecognize: (path) async =>
        path.endsWith('scan.pdf')
            ? okOutcome(name: 'МСМ', ocr: true)
            : okOutcome());
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    c.read(recognitionQueueProvider.notifier)
        .enqueue(['/tmp/scan.pdf', '/tmp/plain.pdf']);
    await settle(c);

    final tasks = c.read(recognitionQueueProvider).tasks;
    expect(tasks[0].ocr, isTrue, reason: 'скан должен помечаться OCR');
    expect(tasks[1].ocr, isFalse);
  });

  test('ошибка распознавания — статус error с текстом', () async {
    final engine = FakeQueueEngine(onRecognize:
        (_) async => const RecognizeOutcome(ok: false, error: 'Бум'));
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/a.pdf']);
    await settle(c);

    final s = c.read(recognitionQueueProvider);
    expect(s.isFinished, isTrue);
    expect(s.errorCount, 1);
    expect(s.tasks.single.status, RecognitionStatus.error);
    expect(s.tasks.single.note, 'Бум');
    expect(c.read(appStateProvider).suppliers, isEmpty);
  });

  test('enqueue во время работы дописывает файлы в конец очереди', () async {
    final gate = Completer<void>();
    final engine = FakeQueueEngine(onRecognize: (path) async {
      if (path.endsWith('slow.pdf')) {
        await gate.future;
        return okOutcome(name: 'Медленный');
      }
      return okOutcome(name: 'Быстрый');
    });
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    final notifier = c.read(recognitionQueueProvider.notifier);
    notifier.enqueue(['/tmp/slow.pdf']);
    await waitRunning(c);

    notifier.enqueue(['/tmp/fast.pdf']);
    gate.complete();
    await settle(c);

    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.map((t) => t.fileName).toList(), ['slow.pdf', 'fast.pdf']);
    expect(s.tasks.every((t) => t.status == RecognitionStatus.done), isTrue);
  });

  test('cancelPending: оставшиеся отменяются, текущий дорабатывает', () async {
    final gate = Completer<void>();
    final engine = FakeQueueEngine(onRecognize: (path) async {
      if (path.endsWith('slow.pdf')) {
        await gate.future;
      }
      return okOutcome();
    });
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    final notifier = c.read(recognitionQueueProvider.notifier);
    notifier.enqueue(['/tmp/slow.pdf', '/tmp/b.pdf', '/tmp/c.pdf']);
    await waitRunning(c);

    notifier.cancelPending();
    var s = c.read(recognitionQueueProvider);
    expect(s.tasks[0].status, RecognitionStatus.running);
    expect(s.tasks[1].status, RecognitionStatus.canceled);
    expect(s.tasks[1].note, 'Отменено');
    expect(s.tasks[2].status, RecognitionStatus.canceled);

    gate.complete();
    await settle(c);
    s = c.read(recognitionQueueProvider);
    expect(s.isFinished, isTrue);
    expect(s.tasks[0].status, RecognitionStatus.done);
    expect(s.tasks[1].status, RecognitionStatus.canceled);
    expect(s.tasks[2].status, RecognitionStatus.canceled);
  });

  test('конфликт пересечений: отдельный блок по решению диалога', () async {
    final engine = FakeQueueEngine(onRecognize: (_) async => okOutcome(
        name: 'Ромашка',
        inn: '7707083893',
        offers: const [
          Offer(id: 'in1', itemName: 'Болт', qty: 1, sumWithVat: 200),
        ]));
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);
    final inter = FakeInteractions(mergeChoice: InvoiceMergeChoice.separate);
    c.read(recognitionQueueProvider.notifier).interactions = inter;
    c.read(appStateProvider.notifier).addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Ромашка',
      inn: '7707083893',
      offers: [Offer(id: 'o1', itemName: 'Болт', qty: 1, sumWithVat: 100)],
    ));

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/new.pdf']);
    await settle(c);

    expect(inter.mergeRequests, ['Ромашка']);
    expect(c.read(appStateProvider).suppliers, hasLength(2));
    expect(c.read(recognitionQueueProvider).tasks.single.note,
        'Добавлен отдельный блок: Ромашка');
  });

  test('конфликт пересечений: отказ в диалоге отменяет файл', () async {
    final engine = FakeQueueEngine(onRecognize: (_) async => okOutcome(
        name: 'Ромашка',
        inn: '7707083893',
        offers: const [
          Offer(id: 'in1', itemName: 'Болт', qty: 1, sumWithVat: 200),
        ]));
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);
    c.read(recognitionQueueProvider.notifier).interactions =
        FakeInteractions(mergeChoice: null);
    c.read(appStateProvider.notifier).addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Ромашка',
      inn: '7707083893',
      offers: [Offer(id: 'o1', itemName: 'Болт', qty: 1, sumWithVat: 100)],
    ));

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/new.pdf']);
    await settle(c);

    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.single.status, RecognitionStatus.canceled);
    expect(s.tasks.single.note, 'Отменено');
    expect(c.read(appStateProvider).suppliers, hasLength(1));
  });

  test('конфликт пересечений без interactions — файл пропускается', () async {
    final engine = FakeQueueEngine(onRecognize: (_) async => okOutcome(
        name: 'Ромашка',
        inn: '7707083893',
        offers: const [
          Offer(id: 'in1', itemName: 'Болт', qty: 1, sumWithVat: 200),
        ]));
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);
    c.read(appStateProvider.notifier).addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Ромашка',
      inn: '7707083893',
      offers: [Offer(id: 'o1', itemName: 'Болт', qty: 1, sumWithVat: 100)],
    ));

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/new.pdf']);
    await settle(c);

    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.single.status, RecognitionStatus.canceled);
    expect(s.tasks.single.note, contains('пропущен'));
    expect(c.read(appStateProvider).suppliers, hasLength(1));
  });

  test('свой xlsx: сессия открывается, состояние становится чистым', () async {
    final engine = FakeQueueEngine(
        onImport: (_) async => ImportOutcome(
            status: ImportStatus.ok, state: AppState(requestName: 'Импорт')));
    final storage = InMemoryStorageService();
    final c = ProviderContainer(overrides: [
      fileEngineProvider.overrideWithValue(engine),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    addTearDown(c.dispose);
    final inter = FakeInteractions(openSession: true);
    c.read(recognitionQueueProvider.notifier).interactions = inter;
    c.read(appStateProvider.notifier).setRequestName('Старое');
    await storage.save(c.read(appStateProvider));

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/book.xlsx']);
    await settle(c);

    expect(inter.openRequests, ['book.xlsx']);
    expect(c.read(appStateProvider).requestName, 'Импорт');
    expect(c.read(isDirtyProvider), isFalse);
    expect(await storage.load(), isNull, reason: 'чистое состояние — файл сессии удаляется');
    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.single.status, RecognitionStatus.done);
    expect(s.tasks.single.note, 'Сессия открыта из book.xlsx');
  });

  test('свой xlsx: отказ в диалоге не трогает сессию', () async {
    final engine = FakeQueueEngine(
        onImport: (_) async => ImportOutcome(
            status: ImportStatus.ok, state: const AppState(requestName: 'Импорт')));
    final storage = InMemoryStorageService();
    final c = ProviderContainer(overrides: [
      fileEngineProvider.overrideWithValue(engine),
      storageServiceProvider.overrideWithValue(storage),
    ]);
    addTearDown(c.dispose);
    c.read(recognitionQueueProvider.notifier).interactions =
        FakeInteractions(openSession: false);
    c.read(appStateProvider.notifier).setRequestName('Старое');
    await storage.save(c.read(appStateProvider));

    c.read(recognitionQueueProvider.notifier).enqueue(['/tmp/book.xlsx']);
    await settle(c);

    final s = c.read(recognitionQueueProvider);
    expect(s.tasks.single.status, RecognitionStatus.canceled);
    expect(s.tasks.single.note, 'Открытие сессии отменено');
    expect(c.read(appStateProvider).requestName, 'Старое');
    expect(await storage.load(), isNotNull);
  });

  test('dismiss до завершения нет-op, после — закрывает; новая партия открывает заново', () async {
    final gate = Completer<void>();
    final engine = FakeQueueEngine(onRecognize: (_) async {
      await gate.future;
      return okOutcome();
    });
    final c = makeContainer(engine: engine);
    addTearDown(c.dispose);

    final notifier = c.read(recognitionQueueProvider.notifier);
    notifier.enqueue(['/tmp/slow.pdf']);
    await waitRunning(c);
    notifier.dismiss();
    expect(c.read(recognitionQueueProvider).dismissed, isFalse);

    gate.complete();
    await settle(c);
    notifier.dismiss();
    expect(c.read(recognitionQueueProvider).dismissed, isTrue);

    notifier.enqueue(['/tmp/next.pdf']);
    final s = c.read(recognitionQueueProvider);
    expect(s.dismissed, isFalse);
    expect(s.tasks.map((t) => t.fileName), ['next.pdf']);
    await settle(c);
    expect(c.read(recognitionQueueProvider).isFinished, isTrue);
  });

  test('пустая очередь не «завершена» и не запущена', () {
    final c = makeContainer();
    addTearDown(c.dispose);
    final s = c.read(recognitionQueueProvider);
    expect(s.tasks, isEmpty);
    expect(s.isFinished, isFalse);
    expect(s.isRunning, isFalse);
  });
}

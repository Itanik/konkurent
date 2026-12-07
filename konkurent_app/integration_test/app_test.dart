import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:konkurent_app/models/app_state.dart';
import 'package:konkurent_app/models/recognition_task.dart';
import 'package:konkurent_app/providers/app_state_provider.dart';
import 'package:konkurent_app/providers/recognition_queue_provider.dart';
import 'package:konkurent_app/providers/recently_linked_provider.dart';
import 'package:konkurent_app/providers/services.dart';
import 'package:konkurent_app/providers/session_provider.dart';
import 'package:konkurent_app/providers/zoom_provider.dart';
import 'package:konkurent_app/services/python_bridge.dart';
import 'package:konkurent_app/services/storage_service.dart';
import 'package:konkurent_app/services/supplier_db.dart';
import 'package:konkurent_app/ui/app.dart';
import 'package:konkurent_app/ui/comparison_table/comparison_table.dart';

/// Движок-заглушка: не запускает Python, отдаёт заданные ответы.
class FakeFileEngine implements FileEngine {
  FakeFileEngine({
    this.recognizeResult,
    this.importResult,
    this.exportResult,
    this.recognizeByPath,
    this.onRecognize,
  });

  RecognizeOutcome? recognizeResult;
  ImportOutcome? importResult;
  ExportOutcome? exportResult;

  /// Исход recognize по точному пути (перекрывает [recognizeResult]) —
  /// для очередей из нескольких файлов с разными ответами.
  final Map<String, RecognizeOutcome>? recognizeByPath;

  /// Полный контроль над вызовом recognize (гейты через Completer —
  /// промежуточные состояния очереди).
  final Future<RecognizeOutcome> Function(String path)? onRecognize;

  @override
  Future<RecognizeOutcome> recognize(String filePath,
      {String? legalFormsPath, String? tesseractPath}) async {
    if (onRecognize != null) return onRecognize!(filePath);
    return recognizeByPath?[filePath] ??
        recognizeResult ??
        const RecognizeOutcome(ok: false, error: 'нет');
  }

  @override
  Future<ImportOutcome> importFile(String filePath) async =>
      importResult ?? const ImportOutcome(status: ImportStatus.foreign);

  @override
  Future<ExportOutcome> export(AppState state, String outputPath,
          {List<Map<String, dynamic>>? bestVariants}) async =>
      exportResult ?? ExportOutcome(ok: true, path: outputPath);
}

Future<void> pumpApp(WidgetTester tester, {FakeFileEngine? engine}) async {
  tester.view.physicalSize = const Size(1600, 1000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        fileEngineProvider.overrideWithValue(engine ?? FakeFileEngine()),
        storageServiceProvider.overrideWithValue(InMemoryStorageService()),
        // БД поставщиков in-memory; если нативная библиотека недоступна —
        // null (фичи памяти просто выключены).
        supplierDbProvider
            .overrideWithValue(SupplierDb.openInMemory()),
      ],
      child: const KonkurentApp(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> tapCell(WidgetTester tester, String key) async {
  final finder = find.byKey(ValueKey(key));
  await tester.ensureVisible(finder);
  await tester.tap(finder, warnIfMissed: false);
  await tester.pumpAndSettle();
}

ProviderContainer containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(ComparisonTable)));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('smoke: пустая таблица и панель инструментов', (tester) async {
    await pumpApp(tester);
    expect(find.text('Таблица пуста'), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar.addSupplier')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar.sort')), findsOneWidget);
    expect(find.byKey(const ValueKey('toolbar.save')), findsOneWidget);
  });

  testWidgets('кнопки масштаба меняют размер таблицы', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'x')],
          ),
        );
    await tester.pumpAndSettle();

    final before =
        tester.getSize(find.byKey(const ValueKey('offerRow.s1.zone.0')));

    await tester.tap(find.byKey(const ValueKey('toolbar.zoomIn')));
    await tester.pumpAndSettle();
    expect(container.read(zoomProvider), closeTo(1.1, 1e-9));
    expect(find.text('110 %'), findsOneWidget);

    final after =
        tester.getSize(find.byKey(const ValueKey('offerRow.s1.zone.0')));
    expect(after.height, greaterThan(before.height));

    await tester.tap(find.byKey(const ValueKey('toolbar.zoomReset')));
    await tester.pumpAndSettle();
    expect(container.read(zoomProvider), 1.0);
  });

  testWidgets('новая сессия очищает таблицу после подтверждения',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'x')],
          ),
        );
    await tester.pumpAndSettle();
    expect(container.read(isDirtyProvider), isTrue);

    await tester.tap(find.byKey(const ValueKey('toolbar.newSession')));
    await tester.pumpAndSettle();
    expect(find.text('Новая сессия?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('newSession.confirm')));
    await tester.pumpAndSettle();

    expect(container.read(appStateProvider).suppliers, isEmpty);
    expect(container.read(isDirtyProvider), isFalse);
  });

  testWidgets('новая сессия на чистой таблице без подтверждения',
      (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('toolbar.newSession')));
    await tester.pumpAndSettle();
    expect(find.text('Новая сессия?'), findsNothing);
  });

  testWidgets('редактирование предложения сохраняется в состоянии',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: const [
              Offer(id: 'o1', itemName: 'Болт', qty: 10, unit: 'шт', sumWithVat: 1000),
            ],
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text('Болт'), findsWidgets);

    await tapCell(tester, 'offer.o1.item');
    await tester.enterText(
        find.byKey(const ValueKey('offer.o1.item.field')), 'Гайка');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final offer = container
        .read(appStateProvider)
        .suppliers
        .first
        .offers
        .first;
    expect(offer.itemName, 'Гайка');
  });

  testWidgets('цена за единицу пересчитывается автоматически', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: 'Болт', qty: 4, sumWithVat: 100),
            ],
          ),
        );
    await tester.pumpAndSettle();

    await tapCell(tester, 'offer.o1.qty');
    await tester.enterText(find.byKey(const ValueKey('offer.o1.qty.field')), '8');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    // Цена теперь редактируемая ячейка — компактный формат без хвостовых нулей.
    expect(find.text('12.5'), findsOneWidget);
  });

  testWidgets('сортировка по сумме переставляет блоки', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Дорогой',
      offers: [Offer(id: 'o1', itemName: 'x', sumWithVat: 500)],
    ));
    notifier.addSupplier(const SupplierBlock(
      id: 's2',
      displayName: 'Дешёвый',
      offers: [Offer(id: 'o2', itemName: 'x', sumWithVat: 100)],
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('toolbar.sort')));
    await tester.pumpAndSettle();

    final order =
        container.read(appStateProvider).suppliers.map((s) => s.id).toList();
    expect(order, ['s2', 's1']);
  });

  testWidgets('добавление поставщика кнопкой создаёт колонку', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byKey(const ValueKey('toolbar.addSupplier')));
    await tester.pumpAndSettle();

    expect(containerOf(tester).read(appStateProvider).suppliers, hasLength(1));
    expect(find.text('Предложено'), findsOneWidget);
    expect(find.text('Сумма'), findsOneWidget);
  });

  testWidgets('распознанный файл создаёт блок поставщика', (tester) async {
    final engine = FakeFileEngine(
      recognizeResult: RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 'recognized',
          displayName: 'Ромашка',
          sourceFileNames: ['invoice.pdf'],
          offers: const [
            Offer(id: 'r1', itemName: 'Болт', qty: 1, sumWithVat: 100),
          ],
        ),
      ),
    );
    await pumpApp(tester, engine: engine);

    // Эмулируем вызов обработки файла через провайдер движка.
    final container = containerOf(tester);
    final outcome = await container.read(fileEngineProvider).recognize('x.pdf');
    container.read(appStateProvider.notifier).addSupplier(outcome.supplier!);
    await tester.pumpAndSettle();

    expect(find.text('Ромашка'), findsWidgets);
    expect(find.text('Болт'), findsWidgets);
  });

  testWidgets('очередь распознавания: статусы, OCR-метка, итог и закрытие',
      (tester) async {
    final engine = FakeFileEngine(recognizeByPath: {
      '/tmp/a.pdf': RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 'a',
          displayName: 'Астра',
          offers: const [
            Offer(id: 'a1', itemName: 'Болт', qty: 1, sumWithVat: 100),
          ],
        ),
      ),
      '/tmp/b.pdf': RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 'b',
          displayName: 'Брусника',
          ocrUsed: true,
          offers: const [
            Offer(id: 'b1', itemName: 'Гайка', qty: 2, sumWithVat: 200),
          ],
        ),
      ),
      '/tmp/c.pdf': const RecognizeOutcome(ok: false, error: 'Бум'),
    });
    await pumpApp(tester, engine: engine);
    final container = containerOf(tester);

    container
        .read(recognitionQueueProvider.notifier)
        .enqueue(['/tmp/a.pdf', '/tmp/b.pdf', '/tmp/c.pdf']);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey<String>('recognition.panel')),
        findsOneWidget);
    expect(find.text('Готово: 2 из 3, ошибок: 1'), findsOneWidget);
    expect(find.text('a.pdf'), findsOneWidget);
    expect(find.byIcon(Icons.check_circle), findsNWidgets(3),
        reason: 'шапка + два завершённых файла');
    expect(find.byIcon(Icons.error), findsOneWidget);
    expect(find.text('OCR'), findsNWidgets(2),
        reason: 'метка в строке панели + в шапке блока «Брусника»');
    expect(find.text('Добавлен поставщик: Астра'), findsOneWidget);
    expect(find.text('Бум'), findsOneWidget);
    expect(container.read(appStateProvider).suppliers, hasLength(2));

    // Закрытие активно только после завершения — и скрывает содержимое.
    await tester.tap(find.byKey(const ValueKey<String>('recognition.close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('recognition.close')),
        findsNothing,
        reason: 'после закрытия содержимое панели скрыто');
    expect(container.read(recognitionQueueProvider).dismissed, isTrue);
  });

  testWidgets('панель сворачивается в чип и разворачивается', (tester) async {
    final engine = FakeFileEngine(
      recognizeResult: RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 'a',
          displayName: 'Астра',
          offers: const [
            Offer(id: 'a1', itemName: 'Болт', qty: 1, sumWithVat: 100),
          ],
        ),
      ),
    );
    await pumpApp(tester, engine: engine);
    final container = containerOf(tester);

    container.read(recognitionQueueProvider.notifier).enqueue(['/tmp/a.pdf']);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('recognition.collapse')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('recognition.chip')),
        findsOneWidget);
    expect(find.byKey(const ValueKey<String>('recognition.close')),
        findsNothing);

    await tester.tap(find.byKey(const ValueKey<String>('recognition.chip')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey<String>('recognition.close')),
        findsOneWidget);
  });

  testWidgets('отмена оставшихся: текущий дорабатывает, остальные отменены',
      (tester) async {
    final gate = Completer<void>();
    final engine = FakeFileEngine(onRecognize: (path) async {
      if (path == '/tmp/slow.pdf') {
        await gate.future;
      }
      return RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 's',
          displayName: 'Астра',
          offers: const [
            Offer(id: 's1', itemName: 'Болт', qty: 1, sumWithVat: 100),
          ],
        ),
      );
    });
    await pumpApp(tester, engine: engine);
    final container = containerOf(tester);

    container
        .read(recognitionQueueProvider.notifier)
        .enqueue(['/tmp/slow.pdf', '/tmp/b.pdf', '/tmp/c.pdf']);
    await tester.pump();
    expect(container.read(recognitionQueueProvider).isRunning, isTrue);

    await tester.tap(find.byKey(const ValueKey<String>('recognition.cancel')));
    await tester.pump();
    final tasks = container.read(recognitionQueueProvider).tasks;
    expect(tasks[0].status, RecognitionStatus.running);
    expect(tasks[1].status, RecognitionStatus.canceled);
    expect(tasks[2].status, RecognitionStatus.canceled);

    gate.complete();
    await tester.pumpAndSettle();
    expect(container.read(recognitionQueueProvider).isFinished, isTrue);
    expect(find.byIcon(Icons.remove_circle_outline), findsNWidgets(2));
    expect(container.read(appStateProvider).suppliers, hasLength(1));
  });

  testWidgets('файлы, добавленные во время работы, обрабатываются следом',
      (tester) async {
    final gate = Completer<void>();
    final engine = FakeFileEngine(onRecognize: (path) async {
      if (path == '/tmp/slow.pdf') {
        await gate.future;
      }
      return RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: path,
          displayName: 'Астра',
          offers: const [
            Offer(id: 's1', itemName: 'Болт', qty: 1, sumWithVat: 100),
          ],
        ),
      );
    });
    await pumpApp(tester, engine: engine);
    final container = containerOf(tester);
    final queue = container.read(recognitionQueueProvider.notifier);

    queue.enqueue(['/tmp/slow.pdf']);
    await tester.pump();
    queue.enqueue(['/tmp/fast.pdf']);
    gate.complete();
    await tester.pumpAndSettle();

    expect(
      container
          .read(recognitionQueueProvider)
          .tasks
          .map((t) => t.fileName)
          .toList(),
      ['slow.pdf', 'fast.pdf'],
    );
    expect(container.read(recognitionQueueProvider).isFinished, isTrue);
    expect(container.read(appStateProvider).suppliers, hasLength(2));
  });

  testWidgets('конфликт пересечений: диалог решает, очередь ждёт ответа',
      (tester) async {
    final engine = FakeFileEngine(recognizeByPath: {
      '/tmp/new.pdf': RecognizeOutcome(
        ok: true,
        supplier: SupplierBlock(
          id: 'b2',
          displayName: 'Ромашка',
          inn: '7707083893',
          offers: const [
            Offer(id: 'n1', itemName: 'Болт', qty: 1, sumWithVat: 200),
          ],
        ),
      ),
    });
    await pumpApp(tester, engine: engine);
    final container = containerOf(tester);
    container.read(appStateProvider.notifier).addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Ромашка',
      inn: '7707083893',
      offers: [Offer(id: 'o1', itemName: 'Болт', qty: 1, sumWithVat: 100)],
    ));
    await tester.pumpAndSettle();

    container
        .read(recognitionQueueProvider.notifier)
        .enqueue(['/tmp/new.pdf']);
    // Диалог открывается, пока строка очереди крутится: спиннер не даёт
    // pumpAndSettle завершиться — ждём диалог покадрово.
    for (var i = 0;
        i < 40 && find.text('Отдельным блоком').evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('Отдельным блоком'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('invoiceMerge.separate')));
    // Очередь завершилась — анимаций больше нет, можно settle.
    await tester.pumpAndSettle();

    expect(container.read(appStateProvider).suppliers, hasLength(2));
    expect(container.read(recognitionQueueProvider).isFinished, isTrue);
    expect(find.text('Добавлен отдельный блок: Ромашка'), findsOneWidget);
  });

  testWidgets('drag предложения меняет порядок внутри блока', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: 'Первый'),
              Offer(id: 'o2', itemName: 'Второй'),
              Offer(id: 'o3', itemName: 'Третий'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    final from = find.byKey(const ValueKey('offer.o3.handle'));
    final to = find.byKey(const ValueKey('offer.o1.handle'));
    final gesture = await tester.startGesture(tester.getCenter(from));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(tester.getCenter(to));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      container
          .read(appStateProvider)
          .suppliers
          .first
          .offers
          .map((o) => o.id)
          .toList(),
      ['o3', 'o1', 'o2'],
    );
  });

  testWidgets('drag блока меняет порядок поставщиков', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Первый',
      offers: [Offer(id: 'a1', itemName: 'x')],
    ));
    notifier.addSupplier(const SupplierBlock(
      id: 's2',
      displayName: 'Второй',
      offers: [Offer(id: 'b1', itemName: 'y')],
    ));
    await tester.pumpAndSettle();

    final from = find.byKey(const ValueKey('supplier.s2.handle'));
    final to = find.byKey(const ValueKey('supplier.s1.handle'));
    final gesture = await tester.startGesture(tester.getCenter(from));
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(tester.getCenter(to));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(
      container.read(appStateProvider).suppliers.map((s) => s.id).toList(),
      ['s2', 's1'],
    );
  });

  testWidgets('Enter после правки двигает выделение вниз (Excel)',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    // Ввод в первую позицию и подтверждение: выделение переходит на строку
    // ниже (зона без привязки, пустая).
    await tapCell(tester, 'fixed.item.0.name');
    await tester.enterText(
        find.byKey(const ValueKey('fixed.item.0.name.field')), 'Из заявки');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(container.read(appStateProvider).requestItems.first.name,
        'Из заявки');

    // Проба выделения: копируем ячейку под курсором — она уже пустая
    // (строка ниже), а не та, что редактировали.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, '');
  });

  testWidgets('F2 начинает правку выделенной ячейки', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4)],
          ),
        );
    await tester.pumpAndSettle();

    // Выделение кликом, Esc (выйти из правки), F2 — правка снова открыта.
    await tapCell(tester, 'offer.o1.item');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offer.o1.item.field')), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.f2);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offer.o1.item.field')), findsOneWidget);

    await tester.enterText(
        find.byKey(const ValueKey('offer.o1.item.field')), 'Болт М8');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
        container.read(appStateProvider).suppliers.first.offers.first.itemName,
        'Болт М8');
  });

  testWidgets('стрелки у края экрана прокручивают список', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              for (var i = 0; i < 30; i++)
                Offer(id: 'o$i', itemName: 'Позиция $i'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    await tapCell(tester, 'fixed.item.0.name');
    // 20 шагов вниз, каждый с анимацией прокрутки.
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump(const Duration(milliseconds: 180));
    }
    await tester.pumpAndSettle();

    // Строка 19 зоны раньше была за экраном — теперь видна.
    final rowTop = tester
        .getTopLeft(find.byKey(const ValueKey('offerRow.s1.zone.18')))
        .dy;
    expect(rowTop, lessThan(1000),
        reason: 'навигация стрелками должна прокручивать список');
  });

  testWidgets('объединённая ячейка — один шаг стрелки', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.updateRequestItem(0, name: 'Гайка М16');
    final rid = container.read(appStateProvider).requestItems.first.id;
    // Поставщик А: 2 строки в группе; поставщик Б: 1 (объединённая) + 1 в зоне.
    notifier.addSupplier(
          SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'a1', itemName: 'Гайка 1', linkedRequestItemId: rid),
              Offer(id: 'a2', itemName: 'Гайка 2', linkedRequestItemId: rid),
            ],
          ),
        );
    notifier.addSupplier(
          SupplierBlock(
            id: 's2',
            displayName: 'Б',
            offers: [
              Offer(id: 'b1', itemName: 'Гайка М16 целая', linkedRequestItemId: rid),
              const Offer(id: 'b2', itemName: 'Лишнее'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    // Фокус на объединённую ячейку поставщика Б (b=1, c=0, строка группы).
    await tapCell(tester, 'offer.b1.item');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    // Один Down должен перекинуть фокус сразу в зону (мимо «продолжения»).
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    var data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, 'Лишнее',
        reason: 'один шаг вниз из merge-ячейки — сразу в зону');

    // И один Up — обратно в ячейку группы.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, 'Гайка М16 целая');
  });

  testWidgets('Esc выходит из правки, Ctrl+C копирует выделение',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4)],
          ),
        );
    await tester.pumpAndSettle();

    await tapCell(tester, 'offer.o1.item');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final data = await Clipboard.getData(Clipboard.kTextPlain);
    expect(data?.text, 'Болт');
  });

  testWidgets('Ctrl+V из поля ввода: 2 колонки → позиции с раздельными кол-во/ед',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    await Clipboard.setData(const ClipboardData(
      text: 'Шпоночный материал 4х4\t5 м.п.\n'
          'Шпоночный материал 5х5\t5 м.п.\n'
          'Труба б/ш 27х4\t20 м.п.',
    ));

    // Клик открывает правку; Ctrl+V с многострочным буфером уходит в
    // grid-вставку от этой ячейки, а не в поле.
    await tapCell(tester, 'fixed.item.0.name');
    await sendPaste(tester);

    final items = container.read(appStateProvider).requestItems;
    expect(items, hasLength(3));
    expect(items[0].name, 'Шпоночный материал 4х4');
    expect(items[0].qty, '5');
    expect(items[0].unit, 'м.п.');
    expect(items[2].name, 'Труба б/ш 27х4');
    expect(items[2].qty, '20');
    expect(items[2].unit, 'м.п.');
  });

  testWidgets('Ctrl+V из поля ввода: 3 колонки вставляются напрямую',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    await Clipboard.setData(const ClipboardData(
        text: 'Болт М8\t10\tшт\nГайка М8\t20\tшт'));
    await tapCell(tester, 'fixed.item.0.name');
    await sendPaste(tester);

    final items = container.read(appStateProvider).requestItems;
    expect(items, hasLength(2));
    expect(items[0].name, 'Болт М8');
    expect(items[0].qty, '10');
    expect(items[0].unit, 'шт');
    expect(items[1].unit, 'шт');
  });

  testWidgets('вставка заявки после распознавания привязывает предложения',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    // Распознали счёт: предложения в зоне без привязки.
    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: 'Гайка DIN 934 М16 цинк', qty: 40),
              Offer(id: 'o2', itemName: 'Болт М8 оцинк.', qty: 10),
            ],
          ),
        );
    await tester.pumpAndSettle();

    // Вставляем заявку (2 строки) → позиционное сопоставление: k-е
    // предложение → k-я позиция, зона схлопывается.
    await Clipboard.setData(const ClipboardData(
        text: 'Гайка DIN934 М16 кл.пр. 8 цинк\t40\tшт\nБолт М8\t10\tшт'));
    await tapCell(tester, 'fixed.item.0.name');
    await sendPaste(tester);

    final state = container.read(appStateProvider);
    final offers = state.suppliers.first.offers;
    final r0 = state.requestItems[0].id;
    final r1 = state.requestItems[1].id;
    // Позиционно: o1 → позиция 1, o2 → позиция 2.
    expect(offers[0].linkedRequestItemId, r0,
        reason: 'k-е предложение привязывается к k-й позиции');
    expect(offers[1].linkedRequestItemId, r1);
    // Подсветка свежесопоставленных.
    expect(container.read(recentlyLinkedProvider),
        containsAll(['o1', 'o2']));
  });

  testWidgets('ввод в пустую строку создаёт предложение', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container
        .read(appStateProvider.notifier)
        .addSupplier(const SupplierBlock(id: 's1', displayName: 'А'));
    await tester.pumpAndSettle();

    await tapCell(tester, 'offer.empty.s1.zone.0.item');
    await tester.enterText(
        find.byKey(const ValueKey('offer.empty.s1.zone.0.item.field')), 'Новая');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final offers = container.read(appStateProvider).suppliers.first.offers;
    expect(offers, hasLength(1));
    expect(offers.first.itemName, 'Новая');
    expect(offers.first.linkedRequestItemId, isNull);
  });

  testWidgets('выбор единицы из подсказки применяется', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4)],
          ),
        );
    await tester.pumpAndSettle();

    // Правка ед.изм: вводим префикс «ш» — словарь предлагает «шт».
    await tapCell(tester, 'offer.o1.unit');
    await tester.enterText(
        find.byKey(const ValueKey('offer.o1.unit.field')), 'ш');
    await tester.pumpAndSettle();

    final suggestion = find.byKey(const ValueKey('offer.o1.unit.suggestion.шт'));
    expect(suggestion, findsOneWidget);
    await tester.tap(suggestion);
    await tester.pumpAndSettle();

    final offer = container.read(appStateProvider).suppliers.first.offers.first;
    expect(offer.unit, 'шт',
        reason: 'выбор из списка должен сразу применяться');
    // Правка закрыта.
    expect(find.byKey(const ValueKey('offer.o1.unit.field')), findsNothing);
  });

  testWidgets('drag предложения вниз вставляет перед целью', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: '1'),
              Offer(id: 'o2', itemName: '2'),
              Offer(id: 'o3', itemName: '3'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    await dragTo(tester, 'offer.o1.handle', 'offer.o3.handle');
    expect(
      container.read(appStateProvider).suppliers.first.offers.map((o) => o.id),
      ['o2', 'o1', 'o3'],
    );
  });

  testWidgets('drag блока вниз меняет порядок поставщиков', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.addSupplier(const SupplierBlock(
      id: 's1',
      displayName: 'Первый',
      offers: [Offer(id: 'a1', itemName: 'x')],
    ));
    notifier.addSupplier(const SupplierBlock(
      id: 's2',
      displayName: 'Второй',
      offers: [Offer(id: 'b1', itemName: 'y')],
    ));
    await tester.pumpAndSettle();

    await dragTo(tester, 'supplier.s1.handle', 'supplier.s2.handle');
    expect(
      container.read(appStateProvider).suppliers.map((s) => s.id).toList(),
      ['s2', 's1'],
    );
  });

  testWidgets('drag заполненной строки на запасную — в конец зоны',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: '1'),
              Offer(id: 'o2', itemName: '2'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    // Запасная пустая строка зоны (0 и 1 заняты o1/o2).
    await dragTo(tester, 'offer.o1.handle', 'offerRow.s1.zone.2');

    final offers = container.read(appStateProvider).suppliers.first.offers;
    expect(offers.map((o) => o.id).toList(), ['o2', 'o1']);
    expect(offers.last.linkedRequestItemId, isNull);
  });

  testWidgets('drag у нижнего края экрана прокручивает список', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    // Длинный блок: 40 предложений — список заведомо не влезает в экран.
    container.read(appStateProvider.notifier).addSupplier(
          SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              for (var i = 0; i < 40; i++)
                Offer(id: 'o$i', itemName: 'Позиция $i'),
            ],
          ),
        );
    await tester.pumpAndSettle();

    // Строка №35 за пределами экрана до прокрутки.
    final before = tester
        .getTopLeft(find.byKey(const ValueKey('offerRow.s1.zone.34')))
        .dy;
    expect(before, greaterThan(990));

    // Берём первый handle и ведём курсор к нижнему краю, держим ~1.2 с:
    // тикер должен прокручивать список, пока курсор в краевой зоне.
    final handle =
        tester.getCenter(find.byKey(const ValueKey('offer.o0.handle')));
    final gesture = await tester.startGesture(handle);
    await tester.pump(const Duration(milliseconds: 50));
    await gesture.moveTo(Offset(handle.dx, 975));
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 400));
      // лёгкое шевеление, чтобы drag не считался завершённым
      await gesture.moveTo(Offset(handle.dx, 975 - i.toDouble()));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    final after = tester
        .getTopLeft(find.byKey(const ValueKey('offerRow.s1.zone.34')))
        .dy;
    expect(after, lessThan(before),
        reason: 'удержание у края должно прокручивать список вниз');
  });

  testWidgets('drag предложения на строку группы привязывает к позиции заявки',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.updateRequestItem(0, name: 'Шпилька М12');
    final rid = container.read(appStateProvider).requestItems.first.id;
    notifier.addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Шпилька М12 цинк')],
          ),
        );
    await tester.pumpAndSettle();

    // Группа r1 — одна строка в группе, key offerRow.s1.g.<rid>.
    await dragTo(tester, 'offer.o1.handle', 'offerRow.s1.g.$rid');

    final offer = container.read(appStateProvider).suppliers.first.offers.first;
    expect(offer.linkedRequestItemId, rid);
  });

  testWidgets('кнопка «Сопоставить» пересматривает все привязки по названиям',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    final notifier = container.read(appStateProvider.notifier);
    notifier.updateRequestItem(0, name: 'Гайка М12');
    notifier.updateRequestItem(1, name: 'Болт М8');
    final r0 = container.read(appStateProvider).requestItems[0].id;
    final r1 = container.read(appStateProvider).requestItems[1].id;
    // Счёт не в порядке заявки: позиальное сопоставление привязало неверно.
    notifier.addSupplier(
          SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              const Offer(id: 'o1', itemName: 'Болт М8 оцинк.'),
              const Offer(id: 'o2', itemName: 'Гайка М12 DIN934 оцинк.'),
            ],
          ),
        );
    notifier.linkOffersPositionally(); // o1 → r0 (неверно), o2 → r1 (неверно)
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('toolbar.autoLink')));
    await tester.pumpAndSettle();

    final offers = container.read(appStateProvider).suppliers.first.offers;
    expect(offers[0].itemName, contains('Болт'));
    expect(offers[0].linkedRequestItemId, r1,
        reason: 'болт переехал на свою позицию');
    expect(offers[1].linkedRequestItemId, r0);
  });

  testWidgets('правка цены пересчитывает сумму', (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4)],
          ),
        );
    await tester.pumpAndSettle();

    await tapCell(tester, 'offer.o1.price');
    await tester.enterText(
        find.byKey(const ValueKey('offer.o1.price.field')), '30');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final offer = container.read(appStateProvider).suppliers.first.offers.first;
    expect(offer.priceDriver, PriceDriver.price);
    expect(offer.priceWithVat, 30);
    // Сумма вычисляется: 30 × 4.
    expect(find.text('120'), findsOneWidget);
  });

  testWidgets('флажок «без НДС» перекидывает значения и меняет базис',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4, sumWithVat: 100)],
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text('100'), findsOneWidget); // сумма в базисе с НДС

    await tester.tap(find.byKey(const ValueKey('supplier.s1.withoutVat')));
    await tester.pumpAndSettle();

    final block = container.read(appStateProvider).suppliers.first;
    expect(block.withoutVat, isTrue);
    // Значение перекинулось в колонку «без НДС» без искажения.
    expect(block.offers.first.sumWithoutVat, 100);
    expect(block.offers.first.sumWithVat, isNull);
    expect(find.text('100'), findsOneWidget); // итог на новом базисе

    // Обратно — значение возвращается в «с НДС».
    await tester.tap(find.byKey(const ValueKey('supplier.s1.withoutVat')));
    await tester.pumpAndSettle();
    final restored = container.read(appStateProvider).suppliers.first;
    expect(restored.withoutVat, isFalse);
    expect(restored.offers.first.sumWithVat, 100);
  });

  testWidgets('кнопка «позиции без НДС» — тумблер: повтор нажимает обратно',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4, sumWithVat: 122)],
          ),
        );
    await tester.pumpAndSettle();

    // 1-е нажатие: значения на «без НДС», колонка с НДС пересчитана.
    await tester.tap(find.byKey(const ValueKey('supplier.s1.vatMove')));
    await tester.pumpAndSettle();

    final moved = container.read(appStateProvider).suppliers.first.offers.first;
    expect(moved.sumWithoutVat, 122);
    expect(moved.sumWithVat, closeTo(122 * 1.22, 1e-9));
    expect(container.read(appStateProvider).suppliers.first.vatMovedToNet,
        isTrue);

    // 2-е нажатие: всё вернулось к исходным значениям.
    await tester.tap(find.byKey(const ValueKey('supplier.s1.vatMove')));
    await tester.pumpAndSettle();

    final back = container.read(appStateProvider).suppliers.first.offers.first;
    expect(back.sumWithVat, 122);
    expect(back.sumWithoutVat, isNull);
    expect(container.read(appStateProvider).suppliers.first.vatMovedToNet,
        isFalse);
  });

  testWidgets('режим сумм показывает суммы позиций и прячет остальные колонки',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [Offer(id: 'o1', itemName: 'Болт', qty: 4, sumWithVat: 100)],
          ),
        );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offer.o1.item')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('toolbar.sumsOnly')));
    await tester.pumpAndSettle();

    // Колонки предложений спрятаны, но ячейка суммы позиции видна, позиции
    // заявки и итог на месте.
    expect(find.byKey(const ValueKey('offer.o1.item')), findsNothing);
    expect(find.byKey(const ValueKey('offer.o1.sum')), findsOneWidget);
    expect(find.byKey(const ValueKey('fixed.item.0.name')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('supplier.s1.meta.contract')), findsOneWidget);
    expect(find.byKey(const ValueKey('supplier.s1.total')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('toolbar.sumsOnly')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('offer.o1.item')), findsOneWidget);
  });

  testWidgets('тумблер показывает пару колонок «без НДС», правка суммы согласована',
      (tester) async {
    await pumpApp(tester);
    final container = containerOf(tester);

    container.read(appStateProvider.notifier).addSupplier(
          const SupplierBlock(
            id: 's1',
            displayName: 'А',
            offers: [
              Offer(id: 'o1', itemName: 'Болт', qty: 4, sumWithVat: 122),
            ],
          ),
        );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('offer.o1.sumNet')), findsNothing);

    await tester.tap(
        find.byKey(const ValueKey('toolbar.showSumWithoutVat')));
    await tester.pumpAndSettle();

    // Пара: цена без НДС + сумма без НДС.
    expect(find.byKey(const ValueKey('offer.o1.priceNet')), findsOneWidget);
    expect(find.byKey(const ValueKey('offer.o1.sumNet')), findsOneWidget);

    // Правка суммы без НДС (50) пересчитывает сторону с НДС (61).
    await tapCell(tester, 'offer.o1.sumNet');
    await tester.enterText(
        find.byKey(const ValueKey('offer.o1.sumNet.field')), '50');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    final offer = container.read(appStateProvider).suppliers.first.offers.first;
    expect(offer.sumWithoutVat, 50);
    // Хранится только введённая сторона; «с НДС» выводится через ставку.
    expect(
        offer.displaySum(withoutVat: false, vat: 0.22), closeTo(61, 1e-9));
  });
}

Future<void> dragTo(
    WidgetTester tester, String fromKey, String toKey) async {
  final from = find.byKey(ValueKey(fromKey));
  final to = find.byKey(ValueKey(toKey));
  final gesture = await tester.startGesture(tester.getCenter(from));
  await tester.pump(const Duration(milliseconds: 50));
  await gesture.moveTo(tester.getCenter(to));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
}

Future<void> sendPaste(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}
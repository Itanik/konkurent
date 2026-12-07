import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/recognition_task.dart';
import '../../providers/recognition_queue_provider.dart';
import '../../providers/zoom_provider.dart';

/// Панель прогресса распознавания (нижний правый угол тела приложения):
/// список файлов очереди с иконками статусов и меткой «OCR» для сканов.
/// Свернуть можно в любой момент (компактный чип с счётчиком), закрыть —
/// только после завершения очереди; новая партия файлов открывает панель
/// заново. Обратная связь по каждому файлу — в [RecognitionTask.note],
/// пофайловые SnackBar'и не используются.
class RecognitionQueuePanel extends ConsumerWidget {
  const RecognitionQueuePanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final queue = ref.watch(recognitionQueueProvider);
    final m = ref.watch(tableMetricsProvider);
    final scheme = Theme.of(context).colorScheme;

    // Всегда Positioned: непозиционированный ребёнок (даже нулевой
    // SizedBox.shrink) заставил бы Stack тела сжаться до него и схлопнул
    // бы таблицу (у Stack из одних positioned-детей размер = constraints).
    return Positioned(
      key: const ValueKey<String>('recognition.panel'),
      bottom: 16 * m.scale,
      right: 16 * m.scale,
      width: 380 * m.scale,
      child: queue.tasks.isEmpty || queue.dismissed
          ? const SizedBox.shrink()
          : Material(
              elevation: 6,
              borderRadius: BorderRadius.circular(12 * m.scale),
              color: scheme.surfaceContainerHighest,
              clipBehavior: Clip.antiAlias,
              child: queue.expanded
                  ? _ExpandedCard(queue: queue, scale: m.scale)
                  : _CollapsedChip(queue: queue, scale: m.scale),
            ),
    );
  }
}

String _queueTitle(RecognitionQueueState queue) {
  if (!queue.isFinished) {
    return 'Распознавание ${queue.processedCount} / ${queue.tasks.length}';
  }
  final errors = queue.errorCount > 0 ? ', ошибок: ${queue.errorCount}' : '';
  return 'Готово: ${queue.doneCount} из ${queue.tasks.length}$errors';
}

/// Иконка статуса задачи (общая для карточки и чипа).
Widget _statusIcon(RecognitionStatus status, double s, ColorScheme scheme) {
  switch (status) {
    case RecognitionStatus.pending:
      return Icon(Icons.radio_button_unchecked,
          size: 18 * s, color: scheme.outlineVariant);
    case RecognitionStatus.running:
      return SizedBox(
        width: 16 * s,
        height: 16 * s,
        child: CircularProgressIndicator(strokeWidth: 2 * s),
      );
    case RecognitionStatus.done:
      return Icon(Icons.check_circle, size: 18 * s, color: scheme.primary);
    case RecognitionStatus.error:
      return Icon(Icons.error, size: 18 * s, color: scheme.error);
    case RecognitionStatus.canceled:
      return Icon(Icons.remove_circle_outline,
          size: 18 * s, color: scheme.outline);
  }
}

Widget _ocrBadge(BuildContext context, double s) {
  return Container(
    padding: EdgeInsets.symmetric(horizontal: 3 * s, vertical: s),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.secondaryContainer,
      borderRadius: BorderRadius.circular(4 * s),
    ),
    child: Text(
      'OCR',
      style: Theme.of(context)
          .textTheme
          .bodySmall
          ?.copyWith(fontSize: 9 * s),
    ),
  );
}

class _ExpandedCard extends ConsumerWidget {
  const _ExpandedCard({required this.queue, required this.scale});

  final RecognitionQueueState queue;
  final double scale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = scale;
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(recognitionQueueProvider.notifier);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(12 * s, 4 * s, 4 * s, 4 * s),
          child: Row(
            children: [
              _statusIcon(
                queue.isRunning
                    ? RecognitionStatus.running
                    : RecognitionStatus.done,
                s,
                scheme,
              ),
              SizedBox(width: 8 * s),
              Expanded(
                child: Text(
                  _queueTitle(queue),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              if (queue.hasPending)
                IconButton(
                  key: const ValueKey<String>('recognition.cancel'),
                  tooltip: 'Отменить оставшиеся',
                  icon: Icon(Icons.cancel_outlined, size: 20 * s),
                  onPressed: notifier.cancelPending,
                ),
              IconButton(
                key: const ValueKey<String>('recognition.collapse'),
                tooltip: 'Свернуть',
                icon: Icon(Icons.keyboard_arrow_down, size: 20 * s),
                onPressed: notifier.toggleExpanded,
              ),
              IconButton(
                key: const ValueKey<String>('recognition.close'),
                tooltip: 'Закрыть',
                icon: Icon(Icons.close, size: 20 * s),
                onPressed: queue.isFinished ? notifier.dismiss : null,
              ),
            ],
          ),
        ),
        Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
        ConstrainedBox(
          constraints: BoxConstraints(maxHeight: 420 * s),
          child: ListView.builder(
            shrinkWrap: true,
            padding: EdgeInsets.symmetric(vertical: 4 * s),
            itemCount: queue.tasks.length,
            itemBuilder: (context, i) => _TaskRow(
              task: queue.tasks[i],
              scale: s,
            ),
          ),
        ),
      ],
    );
  }
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({required this.task, required this.scale});

  final RecognitionTask task;
  final double scale;

  @override
  Widget build(BuildContext context) {
    final s = scale;
    final scheme = Theme.of(context).colorScheme;
    final note = task.note;
    return Padding(
      key: ValueKey<String>('recognition.item.${task.id}'),
      padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 4 * s),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(top: 2 * s),
            child: _statusIcon(task.status, s, scheme),
          ),
          SizedBox(width: 8 * s),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        task.fileName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                    if (task.ocr) ...[
                      SizedBox(width: 6 * s),
                      _ocrBadge(context, s),
                    ],
                  ],
                ),
                if (note != null && note.isNotEmpty)
                  Text(
                    note,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CollapsedChip extends ConsumerWidget {
  const _CollapsedChip({required this.queue, required this.scale});

  final RecognitionQueueState queue;
  final double scale;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = scale;
    final scheme = Theme.of(context).colorScheme;
    final notifier = ref.read(recognitionQueueProvider.notifier);
    return InkWell(
      key: const ValueKey<String>('recognition.chip'),
      onTap: notifier.toggleExpanded,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: 12 * s, vertical: 8 * s),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _statusIcon(
              queue.isRunning
                  ? RecognitionStatus.running
                  : RecognitionStatus.done,
              s,
              scheme,
            ),
            SizedBox(width: 8 * s),
            Flexible(
              child: Text(
                _queueTitle(queue),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            SizedBox(width: 4 * s),
            Icon(Icons.keyboard_arrow_up, size: 18 * s, color: scheme.outline),
          ],
        ),
      ),
    );
  }
}

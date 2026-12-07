import 'app_state.dart';

/// Статус файла в очереди распознавания.
enum RecognitionStatus {
  /// Ждёт своей очереди.
  pending,

  /// Sidecar обрабатывает файл прямо сейчас.
  running,

  /// Файл обработан (блок добавлен/слит, сессия открыта, дубль пропущен).
  done,

  /// Распознать не удалось — [RecognitionTask.note] содержит текст ошибки.
  error,

  /// Отменено: кнопкой «отменить оставшиеся» или отказом в диалоге.
  canceled,
}

/// Задача очереди распознавания — одна строка в панели прогресса
/// (нижний правый угол). Transient-состояние: в [AppState] и session.json
/// не попадает.
class RecognitionTask {
  const RecognitionTask({
    required this.id,
    required this.path,
    required this.fileName,
    this.status = RecognitionStatus.pending,
    this.ocr = false,
    this.note,
  });

  final String id; // newId()

  final String path;

  /// Имя файла без пути — показывается в строке панели.
  final String fileName;

  final RecognitionStatus status;

  /// true — счёт распознан через OCR (скан), в строке показывается метка
  /// «OCR», как в шапке блока поставщика.
  final bool ocr;

  /// Итог по файлу: добавленный поставщик, дубль, текст ошибки, «Отменено».
  final String? note;

  RecognitionTask copyWith({
    RecognitionStatus? status,
    bool? ocr,
    String? note,
  }) =>
      RecognitionTask(
        id: id,
        path: path,
        fileName: fileName,
        status: status ?? this.status,
        ocr: ocr ?? this.ocr,
        note: note ?? this.note,
      );
}

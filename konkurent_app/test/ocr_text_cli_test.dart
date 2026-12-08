import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

/// Хелперы — копия из sidecar_roundtrip_test (тесты не импортируют друг
/// друга): корень репозитория и python из ../.venv.
String? _findRepoRoot() {
  var dir = Directory.current;
  for (var i = 0; i < 5; i++) {
    if (File(p.join(dir.path, 'sidecar.py')).existsSync()) return dir.path;
    final parent = dir.parent;
    if (parent.path == dir.path) break;
    dir = parent;
  }
  return null;
}

String? _python(String root) {
  final unix = p.join(root, '.venv', 'bin', 'python3');
  if (File(unix).existsSync()) return unix;
  final win = p.join(root, '.venv', 'Scripts', 'python.exe');
  if (File(win).existsSync()) return win;
  return null;
}

void main() {
  final root = _findRepoRoot();
  final python = root == null ? null : _python(root);
  final cli = root == null ? null : p.join(root, 'ocr_recog.py');
  final available = root != null && python != null && cli != null;
  final skipReason = available ? null : 'ocr_recog.py/.venv не найдены — пропуск';

  /// tesseract нужен только тестам самого OCR (гвард до генерации фикстуры).
  /// markTestSkipped НЕ останавливает тело теста — после него обязателен
  /// return (иначе Windows CI без tesseract фейлит помеченный тест).
  Future<bool> hasTesseract() async {
    try {
      final r = await Process.run('tesseract', ['--version']);
      return r.exitCode == 0;
    } catch (_) {
      return false;
    }
  }

  /// Синтетический «скан» обычного (не счёта) документа: PIL рисует текст
  /// и сохраняет PNG или image-only PDF. null = нет кириллического шрифта
  /// (зависит от ОС — скипаем, не падаем).
  Future<String?> makeFixture(Directory tmp, {required bool asPdf}) async {
    final path = p.join(tmp.path, asPdf ? 'doc.pdf' : 'doc.png');
    // PDF → image-only с DPI 96; PNG → как есть.
    final save = asPdf ? 'img.save(r"$path", resolution=96.0)'
                       : 'img.save(r"$path")';
    final script = '''
import glob, sys
cands = []
for pat in ("/usr/share/fonts/**/DejaVuSans.ttf",
            "/usr/share/fonts/**/LiberationSans-Regular.ttf",
            "/usr/share/fonts/**/NotoSans-Regular.ttf",
            "/usr/share/fonts/**/NotoSerif-Regular.ttf",
            "C:/Windows/Fonts/arial.ttf", "C:/Windows/Fonts/calibri.ttf"):
    cands += glob.glob(pat, recursive=True)
if not cands:
    sys.exit(3)
from PIL import Image, ImageDraw, ImageFont
img = Image.new("RGB", (1240, 460), "white")
d = ImageDraw.Draw(img)
f = ImageFont.truetype(cands[0], 42)
y = 60
for line in ["Протокол совещания",
             "Присутствовали: Иванов А.А., Петрова М.С.",
             "Решение: согласовать смету 125000 руб.",
             "Город METRO, файл OTK.pdf"]:
    d.text((60, y), line, font=f, fill="black")
    y += 95
$save
''';
    final gen = await Process.run(python!, ['-c', script]);
    if (gen.exitCode == 3) return null;
    expect(gen.exitCode, 0, reason: gen.stderr.toString());
    return path;
  }

  test('вход-картинка без --text отвергается (по умолчанию только PDF)',
      skip: skipReason, () async {
    // Гвард срабатывает до OCR: 1×1 PNG, шрифт и tesseract не нужны.
    final tmp = Directory.systemTemp.createTempSync('konkurent_ocrcli');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final png = p.join(tmp.path, 'one.png');
    final gen = await Process.run(python!, ['-c',
        "from PIL import Image; Image.new('RGB', (10, 10), 'white').save(r'$png')"]);
    expect(gen.exitCode, 0, reason: gen.stderr.toString());

    final r = await Process.run(python, [cli!, png]);
    expect(r.exitCode, isNot(0), reason: 'картинка без --text должна отклоняться');
    expect(r.stderr, contains('--text'));
  });

  test('--text читает PNG: кириллица читается, латиница не сворачивается',
      skip: skipReason, () async {
    if (!await hasTesseract()) {
      markTestSkipped('tesseract не найден в PATH — пропуск');
      return;
    }
    final tmp = Directory.systemTemp.createTempSync('konkurent_ocrcli_png');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final png = await makeFixture(tmp, asPdf: false);
    if (png == null) {
      markTestSkipped('кириллический шрифт не найден — пропуск');
      return;
    }

    final r = await Process.run(python!, [cli!, png, '--text']);
    expect(r.exitCode, 0, reason: r.stderr.toString());
    final text = r.stdout as String;
    expect(text, contains('Протокол совещания'));
    expect(text, contains('125000'));
    // Свёртка гомоглифов в текстовом режиме выключена: METRO и OTK остаются
    // латиницей — все их буквы есть в _HOMOGLYPHS, свёртка превратила бы их
    // в «МЕТRО»/«ОТК». (Слова подобраны по факту: tesseract в смешанной
    // строке часть латиницы читает кириллицей даже без свёртки — «EXPORT»
    // у него становится «ЕХРОКТ», поэтому гвард не на нём.)
    expect(text, contains('METRO'));
    expect(text, contains('OTK'));
  });

  test('--text читает PDF (рендер pypdfium2, как в recognize)',
      skip: skipReason, () async {
    if (!await hasTesseract()) {
      markTestSkipped('tesseract не найден в PATH — пропуск');
      return;
    }
    final tmp = Directory.systemTemp.createTempSync('konkurent_ocrcli_pdf');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final pdf = await makeFixture(tmp, asPdf: true);
    if (pdf == null) {
      markTestSkipped('кириллический шрифт не найден — пропуск');
      return;
    }

    final r = await Process.run(python!, [cli!, pdf, '--text']);
    expect(r.exitCode, 0, reason: r.stderr.toString());
    final text = r.stdout as String;
    expect(text, contains('Протокол совещания'));
    // Без «А.А.»: tesseract в смешанной строке может прочесть латинские
    // глифы кириллицей и наоборот — assert только по устойчивым словам.
    expect(text, contains('Иванов'));
    expect(text, contains('Петрова'));
    expect(text, contains('METRO'));
  });
}

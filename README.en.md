# Comparison Table

A procurement tool: it collects supplier quotes and builds a single comparison
table. The application is **KonkurentApp**, an interactive Flutter Desktop
editor backed by the Python recognition engine (`recog.py`, `normalizer.py`,
`config.json`).

[Русский](README.md) | **English**

---

## KonkurentApp features

- Excel-like table: fixed request columns on the left, supplier blocks scroll
  horizontally; row heights adapt to content.
- Edit any cell in place, including the unit price: enter a price and the sum
  becomes price × qty, enter a sum and the price becomes sum / qty.
- Per-supplier "without VAT" flag and a configurable global VAT rate (config
  file, 22 % by default); the hidden "Sum, without VAT" column is a toolbar
  toggle away.
- Drag individual offers within a block (each supplier's rows are independent)
  and drag whole supplier blocks left/right with a live insertion preview.
- Sort suppliers by total amount — cheapest on the left.
- Fill manually or automatically: drop an invoice (pdf / xlsx / xls / docx) —
  items are recognized, and the supplier name (by legal form) and INN
  (checksum-validated) are extracted from the invoice header.
- Sums-only mode collapses the table down to supplier totals.
- Save the result to xlsx and reopen a previously saved file.
- Autosave the session between launches.
- Zoom 50–200 %, middle-click Windows-style autoscroll, Shift+wheel scrolls
  horizontally.
- Computed values (unit price, totals) are never stored as constants — they are
  derived live and exported as Excel formulas.

---

## Requirements

- **Flutter SDK 3.32+** — [flutter.dev](https://docs.flutter.dev/get-started/install)
- **Python 3.13+**
- **Ghostscript** (`gs` on Linux, `gswin64c` on Windows) —
  [ghostscript.com](https://ghostscript.com). Required for PDF recognition
  (camelot lattice mode).
- **Tesseract** (v5+) —
  [tesseract-ocr.github.io](https://tesseract-ocr.github.io/tessdoc/Installation.html).
  Required for scanned-PDF recognition (OCR). The Russian model is bundled
  with the app; only the binary is needed (Linux: `pacman -S tesseract`,
  Windows: [UB Mannheim installer](https://github.com/UB-Mannheim/tesseract/wiki)).
  It is located via: the `--tesseract` flag → the `KONKURENT_TESSERACT`
  environment variable → the process `PATH` → the typical Windows install
  folders (`Program Files`, `%LOCALAPPDATA%\Programs`). On Windows prefer
  the "install for all users" option (adds the system `PATH` entry); if
  Tesseract is installed but the app still cannot find it, put the full
  path to `tesseract.exe` into `app-config.json` (the `tesseractPath` key) —
  see "Global settings" below.
- Python engine dependencies (`requirements.txt`).

The Linux Flutter build additionally needs `clang`, `cmake`, `ninja-build`,
`pkg-config`, `libgtk-3-dev`, `liblzma-dev`.

---

## Install and run (from source)

```bash
git clone https://github.com/Itanik/konkurent.git
cd konkurent

# Python engine and sidecar bridge
python3 -m venv .venv
.venv/bin/pip install -r requirements.txt      # Windows: .venv\Scripts\pip install -r requirements.txt

# Flutter app
cd konkurent_app
flutter pub get
flutter run -d linux                            # or: flutter run -d windows
```

> **Important:** run the app from the repository root (or bundle the sidecar —
> see below). `PythonBridge` searches upward for `sidecar.py` and uses
> `../.venv/bin/python3`; from any other directory recognition and export cannot
> find the engine.

### Release build

```bash
cd konkurent_app
flutter build linux --release      # → build/linux/x64/release/bundle/
flutter build windows --release    # → build/windows/x64/runner/Release/
```

For a standalone distribution, build the sidecar and place it next to the
executable:

```bash
# from the repository root
.venv/bin/pip install pyinstaller
.venv/bin/pyinstaller --onefile sidecar.py --add-data "config.json:."
# Linux: dist/sidecar → next to bundle/konkurent_app
# Windows: dist\sidecar.exe → next to Release\konkurent_app.exe
```

> If `camelot` pulled in `playa-pdf` with its mypyc runtime, add it to the build
> with the `--add-binary` flag (as CI does, see `.github/workflows/build.yml`),
> otherwise the frozen sidecar fails PDF recognition with
> `ModuleNotFoundError: …__mypyc`.

The app then finds the sidecar next to itself and can run from any directory.

---

## Usage

1. **From an invoice** — drop a file (pdf/xlsx/docx) onto the window. On success a
   new supplier block appears on the right. Scanned PDFs (no text layer) are
   recognized via OCR — such a block gets an "OCR" badge in its header (minor
   recognition errors are possible, double-check the numbers); Tesseract is
   required for these, see the prerequisites above.
2. **Manually** — fill the request rows on the left or add a supplier with the
   toolbar button. There is always an empty editable row at the bottom: start
   typing in it to create an entry, and a new empty row appears below. The "×"
   button deletes a row.
3. **Paste a list** — copy a list of items (one per line) and press Ctrl+V in the
   "Item name" cell: the request rows are filled and grown as needed. It also works
   in a supplier's "Offered" column and via the "Paste list" button in the request
   panel header. Name and quantity are split by tab (Excel copy) or by the last
   comma (`Шпоночный материал 4х4, 5 м.п.`).
4. **Editing** — clicking a cell turns it into an input field; Enter or clicking
   away commits the value. Price and sum are linked both ways: editing the price
   recomputes the sum (and vice versa), "the last edit wins".
5. **Without VAT** — the checkbox in a block header switches the basis (values
   migrate to the without-VAT columns). The icon next to it is for invoices
   where line items are quoted net but the total is gross: values move to the
   net column and the gross column is recomputed. The toolbar toggle reveals
   the other basis' price+sum pair. The VAT rate lives in `app-config.json`
   (app-support, created on first run).
6. **Reordering** — drag the handle (⠿) in a block header to swap suppliers, or a
   row handle to change the order of offers within a block.
7. **Sorting** — the "Sort by total" button puts the cheapest supplier on the left.
8. **Sums-only mode** — a toolbar button collapses the table to the sum columns
   (handy for a quick totals comparison).
9. **Saving** — "Save xlsx" exports the table; "Open…" loads a previously saved
   file. Exported column widths fit their content, except "Item name" and
   "Offered" (fixed width, text wraps).
10. **Zoom** — `− / % / +` buttons in the toolbar or `Ctrl+=` / `Ctrl+-` /
   `Ctrl+0`; `Ctrl`+mouse wheel (outside input fields). 50–200 % zoom changes the
   real cell and font sizes: zooming out fits more offers on screen. Zoom is
   remembered between launches. The middle mouse button starts a Windows-style
   autoscroll; Shift+wheel scrolls horizontally.
11. **New session** — the `New session` button clears the table (with a
   confirmation if there are unsaved changes). An unfinished session is kept
   between launches only while it has unsaved changes; once saved to xlsx it is
   not restored.

---

## `sidecar.py` bridge

The Flutter app never calls Python directly — it runs `sidecar.py` as a child
process and exchanges JSON (one result line on stdout, logs on stderr).

```bash
# Recognize a file
python sidecar.py --action=recognize --file=/abs/path/invoice.pdf

# Export state (AppState JSON on stdin)
python sidecar.py --action=export --output=/abs/path/out.xlsx < state.json

# Open an xlsx produced by this app
python sidecar.py --action=import --file=/abs/path/saved.xlsx
```

An xlsx is considered "ours" if it has a `Заявка` sheet whose A1 starts with
`Заявка:`; otherwise `import` returns `{"status": "foreign"}` and the file is
recognized as a price list.

---

## Global settings

Files in the app-support directory (created on first launch, edited by hand):

- `app-config.json` — `vatRate`, `maxSuppliers`, and `tesseractPath`: the
  full path to `tesseract.exe` for scanned-PDF OCR. Empty means auto-discovery
  (process `PATH`, typical Windows install folders). Use it when Tesseract is
  installed but the app cannot see it: on Windows a GUI process may get a
  different `PATH` than cmd (typical causes — a per-user install combined
  with running the app as another user/administrator, or a `PATH` entry that
  only a configured cmd sees). The error message includes the `PATH` the
  process actually had.
- `legal-forms.json` — legal forms used to recognize the supplier name.
- `units.json` — units of measure and their aliases.

---

## Tests

```bash
cd konkurent_app
flutter analyze                            # static analysis
flutter test                               # unit tests (sidecar tests need ../.venv)
flutter test integration_test -d linux     # UI tests (open a window)

# headless engine run over a folder of PDFs → конкурент <folder>.xlsx
.venv/bin/python3 recog.py /path/to/folder

# OCR of an arbitrary document (not an invoice): text only, PDF or image
.venv/bin/python3 ocr_recog.py --text /path/to/document.pdf
```

---

## Architecture

| Module | Purpose |
|---|---|
| `recog.py` | Core: table extraction, filling the Excel workbook |
| `normalizer.py` | Column normalization (item, qty, total, without VAT) |
| `config.json` | Single source of truth for the output table layout |
| `sidecar.py` | Flutter ↔ Python bridge (recognize / export / import) |
| `konkurent_app/` | Flutter app (Riverpod + Material 3) |

Data flow:

```
invoice (pdf/xlsx/docx) → camelot / pandas → column normalization
→ pandas DataFrame → openpyxl → конкурент <request name>.xlsx
```

- Full model/UI/bridge contract: [`konkurent_app/SPEC.md`](konkurent_app/SPEC.md)
- Development notes: [`AGENTS.md`](AGENTS.md)

---

## CI and releases

- Pushing to `main` builds the Flutter app (Linux + Windows, sidecar bundled) as
  GitHub Actions artifacts (**no** release published).
- A `v*` tag publishes a GitHub Release with the
  `konkurent-app-linux.zip` and `konkurent-app-windows.zip` archives.

```bash
git tag v1.1.0 && git push origin v1.1.0
```

**KonkurentApp** builds from CI include the sidecar; Ghostscript is still
required on the target machine for PDF recognition. Scanned PDFs (no text
layer) are recognized via OCR: the Russian tesseract models are bundled with
the sidecar, but the Tesseract binary itself must be locatable — the
`--tesseract` flag, the `KONKURENT_TESSERACT` variable, the process `PATH`,
or the typical Windows install folders. The app passes `--tesseract` from
`app-config.json`.

---

## License

[MIT](LICENSE)
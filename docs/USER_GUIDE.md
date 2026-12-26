# MoonReader Mac User Guide

MoonReader Mac is a local-first, offline-first native macOS eBook reader for macOS 13+ (Apple Silicon first). Your original imported book files are never overwritten or modified.

## Supported Formats
- **EPUB 2 & EPUB 3** (`.epub`)
- **PDF** (`.pdf`)
- **Comic Archives** (`.cbz`)
- **FictionBook** (`.fb2`)
- **Office & Rich Text** (`.docx`, `.odt`, `.rtf`)
- **Plain Text, Markdown & HTML** (`.txt`, `.md`, `.markdown`, `.html`, `.htm`)

For `CBR`, `MOBI`, `AZW3`, and `DjVu` status and licensing notes, see [FORMATS.md](FORMATS.md).

## Importing & Organizing Your Library
1. Click **Import Books (`+`)** in the toolbar and choose one or more files. Large batches show progress and can be cancelled safely between files.
2. MoonReader stores persistent **security-scoped bookmarks** in SQLite so your library keeps read access across app launches without copying or altering source files.
3. Organize books with **Collections**, **Tags**, **Smart Collections** (rule-based filters), **Duplicates…** (exact BLAKE3 and near-duplicate merge), and **Bulk Edit…**.

## Reading Controls
- **EPUB & Reflowable Documents**:
  - Switch between **Scroll**, **Single Page**, and **Two-Page** layouts.
  - Customize theme (**Light**, **Sepia**, **Dark**, **High Contrast**), font family (**Publisher**, **Serif**, **Sans**, **Mono**), font size (`⌘=` / `⌘-`), line spacing, and page width. Preferences are saved per book.
  - Use **Bookmarks (`⌘B`)** and **Search (`⌘F`)** in the reader sidebar.
  - Turn pages with `←` / `→`, `Space` / `Shift+Space`, `PageUp` / `PageDown`, or two-finger trackpad swipes.
- **PDF Reader**:
  - View thumbnails, document outline, search results (`⌘F`), and Scroll / Single / Two-Page modes.
  - Select text to **Highlight**, **Underline**, or attach a **Note**, or toggle **Draw** for freehand ink markup.
  - Export annotations as **Markdown**, **JSON**, or an **Annotated PDF Copy** (written to a new file).
- **Reading Tools (`Tools` button)**:
  - **Read Aloud**: Offline macOS Text-to-Speech (`AVSpeechSynthesizer`) with voice and speed controls.
  - **Dictionary**: 100% offline lookup via macOS Dictionary (`DCSCopyTextDefinition`).
  - **Translate**: Disabled by default; enable explicitly in **Settings** if you configure an endpoint.

## Online Catalogs (Opt-In)
**Online Catalogs** supports **OPDS Atom feeds** and **Calibre Content Server** libraries. Network access is **off by default** and activates only when you enable it in **Settings** and click **Connect** or **Import**.

## Backup, Restore & Integrity
In **Settings -> Backup & Recovery**:
- **Create Backup (`.mrbackup`)…**: Saves a checksummed SQLite snapshot and cover cache archive.
- **Restore from Backup…**: Validates archive integrity and checksums, creates a `pre-restore-*.sqlite` safety copy of your current database, and restores cleanly.
- **Verify Integrity**: Checks SQLite health and helps relink any moved source files without losing notes or reading progress.

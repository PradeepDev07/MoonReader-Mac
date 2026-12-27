# MoonReader Mac User Guide

MoonReader Mac is an EPUB-first, local-first native macOS eBook library and reader for macOS 13+ (Apple Silicon first). Your original imported EPUB files are never overwritten or modified.

## Supported Format
- **EPUB 2 & EPUB 3** (`.epub`)

If your library previously contained non-EPUB files from earlier versions, those database records and original files remain untouched on disk and are simply hidden in EPUB-first mode.

## Importing & Organizing Your Library
1. Click **Import (`+`)** or press `⌘I` and choose one or more `.epub` files. Large batches show progress and can be cancelled safely between files.
2. MoonReader stores persistent **security-scoped bookmarks** in SQLite so your library keeps read access across app launches and standalone reader windows without copying or altering source files.
3. Browse with **Grid** or **List** views, filter by reading status (**Unread**, **In Progress**, **Finished**), navigate with arrow keys, and press `Return` or `⌘O` to open the selected book.
4. Organize books with **Collections** (create, rename, delete), **Tags**, **Smart Collections**, **Find Duplicates…**, and **Bulk Edit Metadata…**.

## EPUB Reading Experience
- **Layouts & Modes**: Switch between **Scroll**, **Single Page**, and **Two-Page Spread** (on wide windows), or press `⇧⌘F` for **Distraction-Free Reading** (hover near the top edge or press `Esc` / `⇧⌘F` to restore controls).
- **Typography & Themes**: Choose **Light**, **Sepia**, **Dark**, or **High Contrast** themes, **Publisher**, **Serif**, **Sans**, or **Mono** fonts, text size (`⌘=` / `⌘-` / `⌘0`), alignment, measure, line spacing, paragraph spacing, brightness, and **Restore Publisher Formatting** (your custom font selection stays preserved). Preferences persist per book.
- **Navigation, Bookmarks & Search**: Use the collapsible sidebar for **Contents**, **Bookmarks (`⌘B`)**, **Notes**, and **Full-Text Search (`⌘F`)**. Turn pages with `←` / `→`, `Space` / `Shift+Space`, `PageUp` / `PageDown`, or two-finger trackpad swipes.
- **Highlights & Notes**: Select any passage in a chapter to highlight in **Amber**, **Sage**, **Sky**, or **Rose**, attach a note, filter annotations in the sidebar, and click any entry to jump directly back to that passage.
- **Reading Tools**:
  - **Synchronized Read Aloud**: Offline macOS Text-to-Speech (`AVSpeechSynthesizer`) with live sentence/word highlighting, customizable highlight colors, speed presets, and voice selection.
  - **Dictionary**: 100% offline lookup via macOS Dictionary (`DCSCopyTextDefinition`).
  - **Translate**: Disabled by default; enable explicitly in **Settings (`⌘,`) -> Network & Privacy** if you configure an endpoint.

## Online Catalogs (Opt-In)
**Online Catalogs** supports **OPDS Atom feeds** and **Calibre Content Server** libraries for EPUB downloads. Network access is **off by default** and activates only when you enable it in **Settings -> Network & Privacy** and click **Connect** or **Import EPUB**.

## Settings, Statistics, Backup & Integrity
Open **Settings (`⌘,`)** or select **Settings** in the sidebar:
- **General**: Window appearance (**System**, **Light**, **Dark**), default library layout, and app info.
- **Reading**: Default EPUB theme, layout, and base text size for newly opened books.
- **Library**: **Verify Integrity** checks SQLite health and helps relink moved `.epub` files without losing annotations or reading progress.
- **Network & Privacy**: Explicit opt-in toggles for Online Catalogs and Translation.
- **Backup & Data**: **Create Backup (`.mrbackup`)…** saves a BLAKE3-verified snapshot; **Restore from Backup…** validates checksums and creates a pre-restore safety snapshot before restoring.

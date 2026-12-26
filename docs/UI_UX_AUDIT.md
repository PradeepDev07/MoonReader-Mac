# MoonReader Mac — Complete UI/UX Audit

Date: 2026-12-26  
Baseline commit: `2383c6923d5741dc4e9f70c20e15f57dd1d26eae`  
Scope: `apps/macos/Sources/MoonReader/*.swift` (`MoonReaderApp.swift`, `RootView.swift`, `EPUBReaderScreen.swift`, `PDFReaderScreen.swift`, `CBZReaderScreen.swift`, `DocumentReaderScreen.swift`, `LibraryToolsViews.swift`, `ReadingTools.swift`)

---

## Executive Summary

MoonReader Mac already has strong Rust core capabilities (SQLite library catalog, security-hardened EPUB/ZIP handling, FTS5 search, reading sessions, PDF annotations, `.mrbackup`, OPDS/Calibre). However, the SwiftUI presentation layer grew organically across 8 monolithic source files with no shared design tokens, cramped single-row toolbars (`HStack` with up to 15 text-labeled buttons), inconsistent sheet presentation patterns, and missing macOS library polish (no grid view, no library search bar, hidden statistics, scattered secondary management actions).

---

## Prioritized Issue List

### P0 — Critical Usability & Layout Failures
1. **EPUB Reader Toolbar Wrapping & Crowding (`EPUBReaderScreen.swift`)**: 11+ controls (including `Label("Sidebar", ...)`, `Label("Previous", ...)`, `Label("Next", ...)`, a `230pt` segmented picker, `Label("Bookmark", ...)`, `Label("Search", ...)`, Theme picker, `- / 100% / +`, `Label("Typography", ...)`, `Label("Tools", ...)`) are packed into one ungrouped `HStack`. On `1024px` windows or sheets, macOS `.borderless` `Label` titles wrap vertically character-by-character, clip, and compete visually with the reading canvas.
2. **PDF Reader Toolbar Crowding (`PDFReaderScreen.swift`)**: 15 controls (navigation, layout picker, highlight/underline/note/draw, color picker, search, 3 zoom buttons, reading tools) sit in one `HStack`, collapsing labels and squeezing controls.
3. **Reader Canvas vs. Publisher Formatting Control (`EPUBReaderScreen.swift`)**: Global `*` CSS overrides force line-height/font-family aggressively onto `div, span`, with no clean toggle to restore publisher styling and no centered chrome separation between toolbar, sidebar, canvas, and discreet status footer.
4. **Inconsistent Modal / Sheet Sizing & Error Presentation**: Error alerts are duplicated independently across 6+ views with raw `String(describing: error)` messages.

### P1 — High-Impact Navigation & Hierarchy Gaps
5. **Library Missing Grid View, Search, and Clear Selection (`RootView.swift`)**:
   - No Cover Grid vs. Compact List toggle (`View Mode`).
   - No real-time Library search field in the toolbar.
   - Single-click does nothing; opening relies on double-clicking or hitting a small row `Read` button; no keyboard Return/Enter activation or selected card highlight.
   - Toolbar mixes Sort, Format, `Duplicates…`, `Bulk Edit…`, and count in one ungrouped `HStack`.
6. **Sidebar Hierarchy Incomplete (`RootView.swift` `NavigationItem`)**:
   - Flat 5-item list (`Library`, `Recently Read`, `Collections`, `Online Catalogs`, `Settings`) hides **Reading Statistics** inside `Recently Read`, merges **User Collections** and **Smart Collections** awkwardly inside one tab, and has no **Finished** library filter view.
7. **Recently Read Conflated with Statistics (`RootView.swift`)**: `AdvancedStatsPanel` and 4 summary cards sit above the `Recently Read` list instead of having a dedicated `Reading Statistics` destination.
8. **Settings Screen Unstructured (`CoreInfoView` in `RootView.swift`)**: One flat `Form` mixes App Info, Backup/Recovery, Integrity, Online Catalog opt-in, Translation opt-in, and Core status, lacking logical macOS preference categories (`General`, `Appearance`, `Reading`, `Library`, `Privacy`, `Translation`, `Backup & Restore`, `About`).

### P2 — Consistency, Polish & Accessibility
9. **Zero Shared Design System**: Colors (`.quaternary.opacity(0.5)`, `.orange.opacity(0.14)`, `.black.opacity(0.9)`), corner radii (`3`, `5`, `6`, `8`, `10`), paddings (`6`, `8`, `9`, `10`, `12`, `14`, `32`), and card styles are duplicated inline across files.
10. **Secondary Reader Toolbars (`CBZReaderScreen.swift`, `DocumentReaderScreen.swift`)**: Do not share toolbar grouping, fit-to-width vs. fit-to-window (CBZ lacks fit-mode switcher; Document reader packs controls into raw `HStack`), or footer styling with the EPUB/PDF readers.
11. **Secondary Management Sheets (`LibraryToolsViews.swift`, `RootView.swift`)**: Tag management, Collection creation, Smart Collection rule editor, Duplicate Manager, and Bulk Metadata Editor use inconsistent heights, sparse selection feedback, and lack shared header/empty/error states.
12. **Accessibility & Reduced Motion**: Custom interactive rows, cover cards, chart bars, segmented/icon controls, and status bars need uniform `accessibilityLabel`, `accessibilityHint`, `accessibilityValue`, `keyboardShortcut` discoverability tooltips, and `@Environment(\.accessibilityReduceMotion)` awareness.

---

## Screen-by-Screen Audit

| Screen / Flow | Existing State & Code Location | Key Problems Found | Proposed Improvement |
|---|---|---|---|
| **Main Window & Sidebar** | `RootView.swift` (`NavigationSplitView`, `NavigationItem`) | Flat 5-item sidebar; `Recently Read` hosts statistics; Collections mixes regular & smart collections; no Finished view. | Group into **Library** (`All Books`, `Recently Read`, `Finished`), **Collections** (`User Collections`, `Smart Collections`), **Discover** (`Online Catalogs`), **System** (`Reading Statistics`, `Settings`). |
| **Library (All Books)** | `RootView.swift` (`libraryContent`) | List-only rows; no Grid view; no search field; ungrouped `Duplicates…` / `Bulk Edit…` toolbar buttons; no single-click selection or keyboard Return open. | Add `.searchable` toolbar integration, Grid/List toggle, Sort & Format menus, `Manage` overflow menu (`Duplicates…`, `Bulk Edit…`, `Verify Integrity`), uniform cover cards with progress bars, selection ring, hover Read button, and Return/Cmd+O open. |
| **Recently Read & Finished** | `RootView.swift` (`recentReadingContent`) | Mixes `StatCardView` + `AdvancedStatsPanel` above books; no Finished books screen. | Make `Recently Read` a clean timeline of active/recent reads (`progressFraction`, time read, `Continue`); add `Finished` screen for completed (`>= 0.99`) books. |
| **Collections & Smart Collections** | `RootView.swift`, `LibraryToolsViews.swift` | Both squeezed behind one `Collections` sidebar row with cramped top bar and small `Create`/`New Smart Rule…` controls. | Split into clean dedicated destinations (`User Collections`, `Smart Collections`), each with empty state, clear rule summaries, item counts, and Grid/List book opening. |
| **Online Catalogs** | `LibraryToolsViews.swift` (`CatalogBrowserView`) | Raw segmented + text field bar, orange warning box, no clear distinction between connection bar and catalog results. | Use unified toolbar + semantic notice banner (`MoonReaderNoticeBanner`), clean acquisition cards, and clear download/import feedback. |
| **EPUB Reader** | `EPUBReaderScreen.swift` (1,450 lines) | Monolithic file; 11+ items in cramped `HStack` wrapping vertically; always-open sidebar fights narrow windows; global CSS overrides can break publisher layout. | Extract grouped native macOS toolbar (`Navigation`, `Layout` segmented icon/short picker, `Bookmark`/`Search`/`Dictionary`, `Appearance` popover with Theme/Font/Size/LineSpacing/Width/Publisher-Style toggle, `Tools` popover + `More` menu). Add discreet footer (`Chapter · Page · % · est. time left`) and clean collapsible sidebar (`Contents`, `Bookmarks`, `Search`). |
| **PDF Reader** | `PDFReaderScreen.swift` (1,037 lines) | 15 controls in one `HStack`; `Highlight`/`Underline`/`Note`/`Draw` text labels compress and wrap; color picker is text-only dropdown. | Group controls cleanly: `Sidebar` + `Prev/Page/Next`, concise `Annotations` menu/strip (`Highlight`, `Underline`, `Note`, `Draw` icon-only with tooltips + color swatch dots), `Zoom` group (`- / Fit / +`), `Search`, `Tools`, and `More` (display mode & export). |
| **CBZ Reader** | `CBZReaderScreen.swift` (231 lines) | Hardcoded `Color.black.opacity(0.9)` canvas; missing fit-to-width vs. fit-to-window option; cramped page controls. | Align with reader shell tokens, add `Fit Window` / `Fit Width` mode + `Single / Spread` segmented toggle, clean page bar, keyboard shortcuts, and discreet status footer. |
| **Document Reader** | `DocumentReaderScreen.swift` (486 lines) | Inline CSS/theme logic separate from design system; toolbar uses ungrouped `HStack`; missing page width / font controls consistency. | Share `ReaderToolbar`, `ReaderFooter`, theme tokens, typography popover (font size, width, theme), collapsible TOC sidebar, search, and `ReadingToolsPopover`. |
| **Search & Bookmarks** | `EPUBReaderScreen.swift`, `PDFReaderScreen.swift`, `DocumentReaderScreen.swift` | Repeated search boxes & bookmark/annotation lists with inconsistent empty prompts and spacing. | Standardize sidebar search header (`⌘F` focuses field), result count, snippet styling, and bookmark/note empty states using shared design components. |
| **Reading Statistics** | `RootView.swift` (`StatCardView`, `AdvancedStatsPanel`) | Buried inside `Recently Read`; 14-day bars lack day labels/hover context and format breakdown is truncated to `.prefix(4)`. | Dedicated **Reading Statistics** screen with `MoonReaderMetricTile` summary grid, labeled 14-day activity chart (with accessible day/duration descriptions), and full format breakdown list. |
| **Dictionary, TTS & Translation** | `ReadingTools.swift` (`ReadingToolsPopover`) | `Read Aloud` / `Dictionary` / `Translate` tabs use raw `TextField` / `Picker` spacing; translation disabled hint is tiny inline caption. | Refine tab typography, playback controls, selection preview, clear dictionary card, and explicit opt-in notice for translation linking cleanly to Settings. |
| **Application Settings & Backup/Restore** | `RootView.swift` (`CoreInfoView`) | Single monolithic `Form`; no categorized navigation; missing `Appearance` (Light/Dark/System) and default `Reading` settings. | Categorized native macOS Settings layout (`General`, `Appearance`, `Reading`, `Library`, `Privacy`, `Translation`, `Backup & Restore`, `About MoonReader`) with persistent app appearance preference (`@AppStorage`) and safe destructive confirmation dialogs. |
| **Import Workflow, Duplicates, Bulk Edit & Tags** | `RootView.swift`, `LibraryToolsViews.swift` | Import progress banner is plain `HStack` inset; tag sheet uses raw list; bulk edit embeds `150pt` `List` inside `Form`; duplicate list truncates path aggressively with small merge button. | Redesign with `MoonReaderSheets` (`SheetHeader`, `SheetFooter`), clear selection counts, non-truncating subtitle hierarchy, safe confirmation states, and responsive min/ideal sheet sizes. |
| **Empty, Loading, Error & Context Menus** | All files | Empty states duplicated (`EmptyStateView` vs custom `VStack`s); loading spinners unstyled; error alerts scattered without recovery guidance; context menus vary between Library and Collections. | Replace with `MoonReaderEmptyState`, `MoonReaderLoadingState`, `MoonReaderErrorState`, unified alert modifier, and consistent context menus (`Read`, `Add to Collection`, `Manage Tags…`, `Remove from Library`). |

---
name: moonreader-macos-ui-ux
description: Native macOS SwiftUI + AppKit design system, HIG rules, layout conventions, and visual QA workflow for MoonReader Mac. Read before modifying any file under apps/macos/Sources/MoonReader/.
---

# MoonReader Mac — macOS UI/UX Engineering Skill

Read this skill before designing, modifying, or reviewing any SwiftUI or AppKit view in `apps/macos/Sources/MoonReader/`.

## 1. Design Language & `web-design_21st` Research References

MoonReader Mac blends native macOS desktop discipline (Apple Books, Craft, Xcode inspector/toolbar density) with distraction-free editorial reading (Readwise Reader): calm semantic surfaces, restrained accents, generous reading margins, and clear hierarchy.

### `web-design_21st` Discovery Workflow
When introducing or updating a major screen or control pattern:
1. Read MCP schemas in `~/.gemini/antigravity-cli/mcp/web-design_21st/` before calling tools.
2. Call `more({ tool: "get_usage" })` or `find({ query, type: "component", limit: 8 })` to research structural patterns (`component`, `site`, `screen`).
3. Extract **layout structure, grouping, spacing, and interaction hierarchy** only—never paste React/HTML/Tailwind into native screens. Translate every pattern into native SwiftUI + AppKit (`macOS 13+`).
4. Run `check` only when evaluating UI source changes where applicable, and verify with `swift build` / `swift test`.

### Selected `21st.dev` Structural References
- **Grouped Reader Toolbars**: `Canvas Zoom Toolbar` (`https://21st.dev/@cnippet-dev/components/v-toolbar-8`), `HeroUI Toolbar` (`https://21st.dev/@hero_ui/components/heroui-toolbar`), `Image Editor Toolbar` (`https://21st.dev/@cnippet-dev/components/v-toolbar-3`), `PDF Viewer` (`https://21st.dev/@extend-hq/components/pdf-viewer`) -> inspired strict 3-group reader toolbars (`Navigation | Mode/Tools | More/Settings`) using icon buttons + tooltips, concise segmented controls, and popovers instead of crowded horizontal text labels.
- **Collapsible Grouped Sidebar**: `Animated Sidebar` (`https://21st.dev/@starc007/components/animated-sidebar`), `Sidebar 1` (`https://21st.dev/@uiable/components/uiable-sidebar-1`) -> inspired calm section headers (`Library`, `Collections`, `Discover`, `System`), item badges/counts, and unobtrusive selection pills.
- **Structured Book Grid & Cards**: `Cards Grid` (`https://21st.dev/@kavikatiyar/components/cards-grid`) -> inspired consistent card aspect ratios (`2:3` book cover + restrained 2-line metadata + discreet progress indicator) without heavy borders.
- **Categorized Desktop Settings**: `Settings Sidebar Layout` (`https://21st.dev/@felipemenezes098/components/settings-2`), `Settings Panel` (`https://21st.dev/@aadixc0de/components/settings-panel`) -> inspired two-column categorized macOS Settings (`General`, `Appearance`, `Reading`, `Library`, `Privacy`, `Translation`, `Backup & Restore`, `About`).

---

## 2. Non-Negotiable UI Rules

- **Never squeeze controls to fit a toolbar.** Group secondary actions into popovers or `Menu` overflows (`ellipsis.circle`), and keep primary toolbar items icon-only with `.help(...)` tooltips or concise single-word labels.
- **Never allow button labels to wrap into individual characters.** Always attach `.fixedSize()` / explicit min-width or use icon-only buttons (`labelStyle(.iconOnly)`) inside horizontal toolbars.
- **Never introduce inconsistent spacing.** Use `MoonReaderSpacing` and `MoonReaderMetrics` constants—never ad-hoc numbers like `.padding(9)` or `.cornerRadius(5)` scattered across views.
- **Never add controls without understanding their purpose.** Every control must wire to real Rust/AppKit functionality.
- **Never replace native controls with custom controls unnecessarily.** Prefer `NavigationSplitView`, `List`, `Table`/`LazyVGrid`, `.searchable`, `Menu`, `Popover`, `Form(.grouped)`, and `ButtonStyle`.
- **Never sacrifice readability for visual decoration.** Avoid decorative gradients, stacked card borders, and noisy chrome around reading canvases.
- **Never break existing application functionality during redesign.** Preserve Rust FFI contracts, security-scoped bookmarks, SQLite data, and offline-first privacy gates.
- **Preserve macOS 13 compatibility.** Do not use macOS 14+ / 15+ APIs (such as `ContentUnavailableView` or `@Observable` or `.onChange(of:) { old, new in }` two-parameter closure) without `#available(macOS 14, *)` fallbacks.

---

## 3. Design System Tokens & Components (`apps/macos/Sources/MoonReader/DesignSystem/`)

All reusable visual primitives live in `apps/macos/Sources/MoonReader/DesignSystem/`:
- `MoonReaderColors`: Semantic window background, sidebar surface, elevated card surface, hairline border, subtle badge tint, destructive/warning/success tints, and Light/Sepia/Dark/High-Contrast reader palettes.
- `MoonReaderTypography`: Consistent role-based styles (`screenTitle`, `sectionHeader`, `cardTitle`, `cardSubtitle`, `captionMeta`, `monospacedBadge`, `sheetTitle`).
- `MoonReaderSpacing` & `MoonReaderMetrics`: Standard spacing ramp (`xxs: 4`, `xs: 6`, `sm: 8`, `md: 12`, `lg: 16`, `xl: 24`, `xxl: 32`), corner radii (`small: 6`, `medium: 10`, `large: 12`), cover card aspect (`148×212` grid cover, `44×62` list thumbnail), toolbar heights, and reader min/ideal sheet dimensions.
- `MoonReaderButtons`: Primary, secondary, subtle icon toolbar button styles with minimum `28×28` hit targets and focus/hover polish.
- `MoonReaderToolbar`: `ReaderToolbarContainer` + `ReaderToolbarGroup` + `ReaderFooterBar` shared across EPUB, PDF, CBZ, and Document readers.
- `MoonReaderSidebar`: `SidebarSectionHeader` and `SidebarNavRow` with optional badge count.
- `MoonReaderCards`: `BookGridCard`, `BookListRow`, `BookCoverArtwork`, `StatMetricTile`, and `MoonReaderNoticeBanner`.
- `MoonReaderStates`: `MoonReaderEmptyState`, `MoonReaderLoadingState`, and `MoonReaderErrorState`.
- `MoonReaderSheets`: `MoonReaderSheetContainer` (`header + scroll/form content + footer action bar`) and standardized `ErrorAlertModifier`.

---

## 4. Navigation & Window Patterns

- **Main Window (`NavigationSplitView`)**:
  - **Library**: `All Books`, `Recently Read`, `Finished`
  - **Collections**: `User Collections`, `Smart Collections`
  - **Discover**: `Online Catalogs`
  - **System**: `Reading Statistics`, `Settings`
- **Minimum Window Size**: `960 × 640`, responsive up to `1728 × 1117+`.
- **Reader Presentation**: Always use `.sheet(item:)` (never `.sheet(isPresented:)` paired with an optional `BookRecord`) or a typed window/sheet item so SwiftUI never renders an empty sheet box.

---

## 5. Reader-Specific Interaction Design

1. **Reading Canvas First**: Center scrollable text with comfortable measure (`~640–720pt` / `36–52rem`), generous margins, and theme-matched background extending edge-to-edge. Provide a clear **"Restore Publisher Formatting"** toggle in the Appearance popover for EPUBs.
2. **Grouped Reader Toolbar (3 regions)**:
   - *Leading*: Sidebar toggle, Previous/Next chapter or page (`←` / `→`).
   - *Center*: Segmented layout mode (`Scroll` / `Page` / `Spread` via compact icons/short labels that never wrap).
   - *Trailing*: Bookmark (`⌘B`), Search (`⌘F`), Appearance popover (`Aa`), Tools popover (`Read Aloud / Dictionary / Translate`), More menu (`Restore Publisher Styles`, keyboard shortcuts reference, export).
3. **Discreet Reader Footer**: Single hairline-separated bar showing `Chapter Title · Page X of Y · Z% complete` in `.caption.monospacedDigit()`, low contrast so it never distracts.
4. **Collapsible Reader Sidebar**: Toggleable (`240–280pt`), defaults cleanly without crushing the `1024×700` reading column.

---

## 6. Accessibility, Keyboard Shortcuts & VoiceOver

- Every icon-only button **must** define `.accessibilityLabel(...)` and `.help(...)`.
- Every book card/row must expose combined title, format, author, and reading progress to VoiceOver, plus `.accessibilityHint(...)` explaining open/context actions.
- Essential shortcuts:
  - `⌘I` / `+`: Import Books
  - `⌘F`: Search (Library or Reader)
  - `⌘B`: Add Bookmark (EPUB)
  - `⌘-` / `⌘=`: Decrease / Increase text size or zoom
  - `←` / `→`, `Space` / `Shift+Space`: Turn page or step chapter
  - `Esc`: Close active reader sheet cleanly (saving session & position)
- Destructive actions (remove book, delete collection/annotation, restore backup) always require explicit `.destructive` button roles and confirmations where irreversible.
- Respect `@Environment(\.accessibilityReduceMotion)` when animating transitions or progress updates.

---

## 7. Visual QA Checklist

Verify changes at `1024×700`, `1280×800`, `1440×900`, and `1728×1117` in **Light** and **Dark** appearances:
- [ ] Zero clipped labels or vertical single-character wrapping in any toolbar.
- [ ] Reader sheet opens cleanly on single-click `Read` / double-click / `Return`, never empty.
- [ ] Sidebar expanded and collapsed leave ample reading width.
- [ ] Long book titles (`> 80 chars`), missing covers, empty states, loading spinners, and error banners lay out cleanly without horizontal overflow.
- [ ] `swift build` and `swift test` pass (`macos-latest` CI & local), and `scripts/package-macos.sh` produces a valid signed `.app`/`.dmg`.

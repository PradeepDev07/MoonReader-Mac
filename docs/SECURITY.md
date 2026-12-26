# Security and Privacy Review

MoonReader Mac is designed as a **local-first, offline-first** native macOS application. Imported documents are treated as untrusted input.

## Threat Model & Defenses

### 1. Untrusted Archive & ZIP Bomb Protection (`archive.rs`)
- **Limits enforced before decompression** (`ArchiveLimits`):
  - Maximum archive entries: `20,000`
  - Maximum single entry uncompressed size: `32 MiB` (`2 MiB` for XML metadata/OPF/nav)
  - Maximum total archive uncompressed size: `512 MiB`
  - Compression ratio guard: rejects entries exceeding `200:1` compression ratio (`> 64 KiB`) or spoofed zero compressed size.
- **Path & Symlink validation**:
  - Rejects leading `/`, `..`, `.`, `\`, `:`, `?`, `#`, `%`, null bytes, and POSIX symlinks (`0o120000`) across EPUB, CBZ, DOCX, ODT, and `.mrbackup` archives.
- **Streaming read caps**: every `Read` call uses `.take(max_bytes + 1)` so spoofed ZIP headers cannot cause unbounded allocations.

### 2. WebKit & Active Content Isolation (`epub.rs`, `EPUBReaderScreen.swift`, `DocumentReaderScreen.swift`)
- Untrusted document JavaScript is disabled: `WKWebViewConfiguration.defaultWebpagePreferences.allowsContentJavaScript = false`.
- Reader appearance, scroll tracking, and search highlight scripts execute strictly inside `WKContentWorld.defaultClient`, isolated from page content.
- Custom `WKURLSchemeHandler` (`moonreader-epub://`) enforces path validation, allow-listed MIME types, `X-Content-Type-Options: nosniff`, and strict `Content-Security-Policy` (`script-src 'none'; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'`).
- Defense-in-depth Rust sanitizers (`sanitize_markup`, `sanitize_css`) strip `<script>`, `<iframe>`, `<object>`, `<embed>`, `<applet>`, `<base>`, `<meta http-equiv="refresh">`, `on*` event attributes, `javascript:`/`vbscript:`/`data:text/html` URIs, `expression(...)`, and remote `http(s)://` asset loads before bytes reach WebKit.
- `WKNavigationDelegate` cancels any navigation outside `moonreader-epub://`.

### 3. XML Safety (`roxmltree` & `archive.rs`)
- All XML parsing (EPUB `container.xml`/OPF/NCX/nav, FB2, DOCX, ODT, OPDS Atom) uses pure-Rust `roxmltree`, which never resolves external DTDs or fetches network/local resources, and enforces a bounded node limit (`500,000` nodes).
- DTD declarations remain disabled (`allow_dtd: false`) on strict metadata containers (`META-INF/container.xml`, DOCX, ODT, and OPDS Atom feeds).
- EPUB OPF/NCX/nav and FB2 XML pre-validate any DOCTYPE prolog and internal subset structurally before parsing: parameter entities (`<!ENTITY % ...>`), external entities (`SYSTEM`/`PUBLIC`), and recursive/chained entity expansion are rejected, and safe internal literal entities are bounded to `64` entries / `1024` bytes each (`16 KiB` total).

### 4. Original File Preservation & Backup Integrity (`library.rs`, `backup.rs`)
- Original imported books are never overwritten or deleted. Annotations, bookmarks, reading positions, and preferences reside separately in SQLite (`~/Library/Application Support/MoonReader/database/moonreader.sqlite`).
- Restoring a `.mrbackup` archive verifies the BLAKE3 checksum of `moonreader.sqlite`, runs `PRAGMA integrity_check` and schema migrations in a staging directory, and writes an automatic `pre-restore-*.sqlite` safety copy before replacing the live database.

### 5. Network & Privacy Guarantees
- No accounts, analytics, or telemetry exist.
- Normal reading, search, TTS (`AVSpeechSynthesizer`), and offline dictionary lookup (`DCSCopyTextDefinition`) perform **zero** network requests.
- Optional Translation, OPDS, and Calibre features are **disabled by default** and gated behind explicit user opt-in settings and explicit user-initiated actions.

### 6. Rust Memory Safety
- Workspace lint `[workspace.lints.rust] unsafe_code = "forbid"` forbids any `unsafe` blocks in `moonreader-core`.

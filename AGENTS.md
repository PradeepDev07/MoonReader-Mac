# Agent engineering instructions

## Before changing code
- Read this file, README.md, docs/ARCHITECTURE.md and docs/ROADMAP.md.
- Before modifying any macOS SwiftUI or AppKit UI under `apps/macos`, read `skills/moonreader-macos-ui-ux/SKILL.md` and `docs/UI_UX_AUDIT.md`.
- Inspect the existing implementation and current git diff before editing.
- Do not overwrite user changes or claim a feature is implemented without working code and tests.

## Architecture
- macOS UI belongs in SwiftUI/AppKit under apps/macos.
- Reusable domain logic, document inspection, metadata, indexing and persistence belong in Rust crates.
- Keep the Rust/Swift boundary narrow and typed. UniFFI is the planned bridge.
- Use WebKit for EPUB rendering and PDFKit for PDF viewing/annotation; do not implement a browser or PDF renderer from scratch.
- Local-only is the current product requirement. Do not add accounts, telemetry, remote sync or cloud dependencies.

## Safety and data integrity
- Treat imported books, archive entries, HTML, XML, CSS and images as untrusted.
- Defend against path traversal, zip bombs, oversized files, malformed documents and remote-resource tracking.
- Do not execute scripts from imported EPUB content.
- Preserve original book files. Store app metadata and annotations separately.
- Use security-scoped bookmarks for user-selected external folders when needed.
- Never delete or rewrite user data as part of migrations without a tested backup/recovery plan.

## Quality
- Add unit tests for Rust logic and Swift tests for UI/domain adapters.
- Run formatting, linting and tests relevant to every change.
- Keep dependencies minimal; review license, maintenance and platform compatibility before adding them.
- Avoid unsupported claims in docs and UI. Mark planned functionality as planned.
- Update docs/ROADMAP.md and README.md when project status changes.
- Prefer small, reviewable commits with descriptive messages.

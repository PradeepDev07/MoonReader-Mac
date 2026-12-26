# Additional Format Feasibility and License Review

This document evaluates formats requested for evaluation in Phase 0.6 (`CBR`, `MOBI`, `AZW3`, and `DjVu`) against MoonReader Mac's requirements: MIT licensing, `unsafe_code = "forbid"` in `crates/moonreader-core`, offline-first operation, untrusted-input safety, and macOS 13+ Apple Silicon compatibility.

## Summary Matrix

| Format | Container / Codec | Feasibility | Licensing & Security Assessment | Recommendation |
| --- | --- | --- | --- | --- |
| **CBR** | RAR v4 / RAR v5 (`Rar!`) | Medium | Official `unrar` C++ library uses a **source-available non-free license** (prohibits using the source to recreate a RAR compressor and imposes redistribution restrictions incompatible with pure MIT). Pure-Rust RAR crates are incomplete for RAR5 or rely on `unrar` C FFI. | **Defer** unless an MIT-compatible pure-Rust RARv5 decoder matures, or treat as an optional user-installed external helper. |
| **MOBI** | PalmDOC / MOBI6 | High (unencrypted only) | Binary Palm Database (`PDB`) + PalmDOC/HuffDIC compression + HTML markup. Pure-Rust MIT implementation is feasible for **DRM-free** files. DRM-protected files must be rejected cleanly with a clear user message. | **Implementable (DRM-free only)** in a dedicated pure-Rust PalmDOC/MOBI parser feeding `sanitize_markup` -> `DocumentReaderScreen`. |
| **AZW3 (KF8)** | PalmDB + KF8 / joint MOBI | Medium (unencrypted only) | DRM-free KF8 embeds an HTML5/CSS/image section tree inside a PalmDB container; DRM-protected `.azw3` files use Kindle DRM and **cannot** be opened without violating DRM circumvention rules. | **Implementable for DRM-free files only** alongside MOBI6; reject DRM-encrypted headers explicitly. |
| **DjVu** | IW44 wavelet + JB2 bitonal | Low without GPL | Reference decoder `DjVuLibre` is **GPL-2.0**, which is incompatible with MoonReader Mac's MIT workspace license unless isolated out-of-process or relicensed. No mature pure-Rust MIT DjVu decoder exists. | **Not recommended** for in-process linking under MIT; revisit only if a permissively licensed decoder becomes available. |

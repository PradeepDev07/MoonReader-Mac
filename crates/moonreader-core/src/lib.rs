//! Domain foundation for MoonReader Mac.
//!
//! The core owns catalog metadata and document identification. The Swift UI owns
//! native file selection and rendering; original book files are never modified.

uniffi::setup_scaffolding!();

pub mod app_info;
pub mod archive;
pub mod backup;
pub mod epub;
pub mod error;
pub mod formats;
pub mod library;
pub mod library_tools;
pub mod pdf_annotations;
pub mod reader;

pub use app_info::AppInfo;
pub use archive::{ArchiveSummary, inspect_epub_archive};
pub use backup::{
    BackupSummary, LibraryIntegrityReport, MissingBookEntry, create_library_backup,
    relink_book_file, restore_library_backup, verify_library_integrity,
};
pub use epub::{EpubResource, read_epub_resource};
pub use error::CoreError;
pub use formats::{
    CbzContents, CbzPage, RenderedDocument, inspect_cbz, read_cbz_page, render_document_html,
};
pub use library::{
    BookFormat, BookRecord, CollectionRecord, EpubContents, EpubNavigationItem, EpubSpineItem,
    TagRecord, add_book_to_collection, add_tag_to_book, create_collection, create_tag,
    get_bookmark, inspect_epub, list_books_in_collection, list_collections, list_tags,
    list_tags_for_book, remove_book_from_collection, remove_tag_from_book, store_bookmark,
    update_book_metadata,
};
pub use library_tools::{
    BulkMetadataPatch, DuplicateGroup, DuplicateMatchReason, NewSmartCollection,
    OpdsAcquisitionLink, OpdsEntry, OpdsFeed, SmartCollectionRule, bulk_update_books,
    create_smart_collection, delete_smart_collection, evaluate_smart_collection,
    find_duplicate_groups, list_smart_collections, merge_duplicate_books, parse_calibre_books_json,
    parse_opds_feed,
};
pub use pdf_annotations::{
    NewPdfAnnotation, PdfAnnotationExportFormat, PdfAnnotationKind, PdfAnnotationRecord,
    PdfInkStroke, PdfPoint, PdfRect, delete_pdf_annotation, export_pdf_annotations,
    import_pdf_annotations_json, list_pdf_annotations, save_pdf_annotation,
    update_pdf_annotation_note,
};
pub use reader::{
    AdvancedReadingStats, BookPreferences, DailyReadingBucket, EpubSearchMatch,
    FormatReadingBreakdown, ReaderBookmark, ReaderLayoutMode, ReadingHistoryEntry, ReadingPosition,
    ReadingStatistics, add_reader_bookmark, delete_reader_bookmark,
    get_advanced_reading_statistics, get_book_preferences, get_reading_position,
    get_reading_statistics, list_reader_bookmarks, list_recent_reading_history,
    record_reading_session, save_book_preferences, save_reading_position, search_epub_text,
};

/// Return immutable application identity and runtime platform information.
#[uniffi::export]
pub fn app_info() -> AppInfo {
    AppInfo::current()
}

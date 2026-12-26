//! Domain foundation for MoonReader Mac.
//!
//! The core owns catalog metadata and document identification. The Swift UI owns
//! native file selection and rendering; original book files are never modified.

uniffi::setup_scaffolding!();

pub mod app_info;
pub mod error;\npub mod epub;
pub mod library;

pub use app_info::AppInfo;
pub use error::CoreError;\npub use epub::{EpubResource, read_epub_resource};
pub use library::{
    BookFormat, BookRecord, CollectionRecord, EpubContents, EpubNavigationItem, EpubSpineItem,
    TagRecord, add_book_to_collection, add_tag_to_book, create_collection, create_tag,
    get_bookmark, inspect_epub, list_books_in_collection, list_collections, list_tags,
    list_tags_for_book, remove_book_from_collection, remove_tag_from_book, store_bookmark,
    update_book_metadata,
};

/// Return immutable application identity and runtime platform information.
#[uniffi::export]
pub fn app_info() -> AppInfo {
    AppInfo::current()
}

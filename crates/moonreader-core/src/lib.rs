//! Domain foundation for MoonReader Mac.
//!
//! The core owns catalog metadata and document identification. The Swift UI owns
//! native file selection and rendering; original book files are never modified.

uniffi::setup_scaffolding!();

pub mod app_info;
pub mod error;
pub mod library;

pub use app_info::AppInfo;
pub use error::CoreError;
pub use library::{BookFormat, BookRecord, get_bookmark, store_bookmark};

/// Return immutable application identity and runtime platform information.
#[uniffi::export]
pub fn app_info() -> AppInfo {
    AppInfo::current()
}

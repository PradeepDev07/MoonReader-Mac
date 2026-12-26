//! Domain foundation for MoonReader Mac.
//!
//! Document parsing and persistence will be added behind stable, testable APIs.
//! The Swift interface must not depend on internal implementation details.

uniffi::setup_scaffolding!();

pub mod app_info;
pub mod error;

pub use app_info::AppInfo;
pub use error::CoreError;

/// Return immutable application identity and runtime platform information.
#[uniffi::export]
pub fn app_info() -> AppInfo {
    AppInfo::current()
}

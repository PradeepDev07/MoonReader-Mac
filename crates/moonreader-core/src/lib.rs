//! Domain foundation for MoonReader Mac.
//!
//! Document parsing and persistence will be added behind stable, testable APIs.
//! The Swift interface must not depend on internal implementation details.

pub mod app_info;
pub mod error;

pub use app_info::AppInfo;
pub use error::CoreError;

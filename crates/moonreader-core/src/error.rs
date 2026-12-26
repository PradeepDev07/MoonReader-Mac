/// Errors returned by MoonReader core operations.
#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("invalid input: {0}")]
    InvalidInput(String),

    #[error("storage error: {0}")]
    Storage(String),

    #[error("unsupported format: {0}")]
    UnsupportedFormat(String),

    #[error("document error: {0}")]
    Document(String),
}

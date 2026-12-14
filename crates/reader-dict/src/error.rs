use reader_model::ReaderError;

/// Errors raised specifically by the dictionary/lemmatizer layer.
#[derive(Debug, thiserror::Error)]
pub enum DictError {
    #[error("dictionary not available")]
    Unavailable,

    #[error("sqlite error: {0}")]
    Sqlite(#[from] rusqlite::Error),

    #[error("io error: {0}")]
    Io(#[from] std::io::Error),
}

impl From<DictError> for ReaderError {
    fn from(err: DictError) -> Self {
        match err {
            DictError::Unavailable => {
                ReaderError::NotFound("dictionary unavailable".to_string())
            }
            DictError::Sqlite(e) => ReaderError::Storage(format!("dict: {e}")),
            DictError::Io(e) => ReaderError::Io(e),
        }
    }
}

pub type DictResult<T> = std::result::Result<T, DictError>;

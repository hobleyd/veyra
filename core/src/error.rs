use std::fmt;

/// Every failure the engine reports to the app. Kept as text because the app
/// only ever shows it; `code` carries the Subsonic error code when there is one
/// (40 = wrong username or password, 70 = not found).
#[derive(Debug, Clone, PartialEq)]
pub struct Error {
    pub code: Option<i64>,
    pub message: String,
}

pub type Result<T> = std::result::Result<T, Error>;

impl Error {
    pub fn new(message: impl Into<String>) -> Self {
        Error { code: None, message: message.into() }
    }

    pub fn subsonic(code: i64, message: impl Into<String>) -> Self {
        Error { code: Some(code), message: message.into() }
    }

    pub fn cancelled() -> Self {
        Error::new("cancelled")
    }

    /// Whether a web server answered that there's no such thing (HTTP 404).
    pub fn is_not_found(&self) -> bool {
        self.code.is_none() && self.message == "the server answered HTTP 404"
    }

    pub fn is_cancelled(&self) -> bool {
        self.code.is_none() && self.message == "cancelled"
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for Error {}

impl From<rusqlite::Error> for Error {
    fn from(e: rusqlite::Error) -> Self {
        Error::new(format!("database: {e}"))
    }
}

impl From<std::io::Error> for Error {
    fn from(e: std::io::Error) -> Self {
        Error::new(format!("file: {e}"))
    }
}

impl From<serde_json::Error> for Error {
    fn from(e: serde_json::Error) -> Self {
        Error::new(format!("unexpected reply: {e}"))
    }
}

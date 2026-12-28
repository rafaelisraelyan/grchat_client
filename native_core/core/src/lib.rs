//! GRChat JSONL/TLS client. The caller owns the Tokio runtime.
#![forbid(unsafe_code)]

mod client;
mod endpoint;
pub mod files;
pub mod protocol;
mod socket;
pub mod sync;

pub use client::{Client, Event, Request};
pub use endpoint::Endpoint;

/// Stable, payload-free errors. Never propagate a server line, credentials,
/// certificate contents, a path, or a parser's source snippet as diagnostics.
#[derive(Debug, Copy, Clone, PartialEq, Eq)]
pub enum Fault {
    Invalid,
    Oversized,
    Signature,
    Offline,
    Network,
    Tls,
    TimedOut,
    Cancelled,
    Duplicate,
    Ambiguous,
    Busy,
    Overflow,
    Shutdown,
    FileIo,
    FileChanged,
    Integrity,
}

//! Byte-preserving framing. Parse only the routing fields in Rust. Recipients
//! still get the exact server JSON (including unknown fields) for compatibility.

use aws_lc_rs::signature::{ED25519, UnparsedPublicKey};
use bytes::BytesMut;
use serde::Deserialize;
use serde_json::{Value, value::RawValue};
use zeroize::Zeroizing;

use crate::Fault;

/// Java BoundedJsonlReader counts bytes, excluding LF and optional CR.
pub const MAX_REQUEST: usize = 64 * 1024;
/// Server-to-client pages and four-chunk file windows exceed MAX_REQUEST.
/// A default server outbound buffer of 4 Mi UTF-16 code units fits in 12 MiB.
pub const MAX_RESPONSE: usize = 12 * 1024 * 1024;
const RETAINED_BYTES: usize = 256 * 1024;

/// One complete JSONL envelope. Only the routing code may take ownership.
/// A callback that ignores a malformed or obsolete response pays no copy.
pub(crate) struct ReceivedLine<'a>(&'a mut BytesMut);

impl ReceivedLine<'_> {
    pub(crate) fn bytes(&mut self) -> &mut [u8] {
        self.0.as_mut()
    }

    pub(crate) fn into_text(self) -> Result<String, Fault> {
        let bytes = if self.0.len() > RETAINED_BYTES {
            // This staging allocation would be discarded anyway. Remove
            // spare capacity so the event byte budget still covers the
            // entire buffer, even after a power-of-two growth step.
            let owned: Vec<u8> = std::mem::take(self.0).into();
            owned.into_boxed_slice().into_vec()
        } else {
            self.0.to_vec()
        };
        String::from_utf8(bytes).map_err(|_| Fault::Invalid)
    }
}

#[derive(Default)]
pub struct Lines {
    pending: BytesMut,
}

impl Lines {
    /// Each LF closes exactly one frame. A callback error stops the decoder.
    /// Callers must retire the stream on a framing error, never resynchronize
    /// mid-message. split_off is avoided to keep the staging buffer reusable.
    pub fn feed(
        &mut self,
        bytes: &[u8],
        mut on_line: impl FnMut(&mut [u8]) -> Result<(), Fault>,
    ) -> Result<(), Fault> {
        self.feed_received(bytes, |mut line| on_line(line.bytes()))
    }

    pub(crate) fn feed_received(
        &mut self,
        mut bytes: &[u8],
        mut on_line: impl FnMut(ReceivedLine<'_>) -> Result<(), Fault>,
    ) -> Result<(), Fault> {
        while !bytes.is_empty() {
            let at = memchr::memchr(b'\n', bytes);
            let take = at.unwrap_or(bytes.len());
            if take > MAX_RESPONSE + 1 - self.pending.len() {
                return Err(Fault::Oversized);
            }
            self.pending.extend_from_slice(&bytes[..take]);
            if self.pending.len() > MAX_RESPONSE && self.pending.last() != Some(&b'\r') {
                return Err(Fault::Oversized);
            }
            if at.is_none() {
                break;
            }
            let len = self.pending.len() - usize::from(self.pending.last() == Some(&b'\r'));
            if len > 0 {
                self.pending.truncate(len);
                on_line(ReceivedLine(&mut self.pending))?;
            }
            self.pending.clear();
            // Don't retain a large history page for the lifetime of a connection.
            if self.pending.capacity() > RETAINED_BYTES {
                self.pending = BytesMut::new();
            }
            bytes = &bytes[take + 1..];
        }
        Ok(())
    }

    pub fn incomplete(&self) -> bool {
        !self.pending.is_empty()
    }
}

#[cfg(test)]
#[path = "storage_probe.rs"]
mod storage_probe;

pub fn new_request_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

pub(crate) fn encode(verb: &str, id: &str, fields: &str) -> Result<Zeroizing<Vec<u8>>, Fault> {
    if verb.is_empty() || verb.len() > 128 || id.is_empty() || id.len() > 256 {
        return Err(Fault::Invalid);
    }
    if fields.len() > MAX_REQUEST {
        return Err(Fault::Oversized);
    }
    let mut fields: serde_json::Map<String, Value> =
        serde_json::from_str(fields).map_err(|_| Fault::Invalid)?;
    if ["v", "type", "req_id"]
        .iter()
        .any(|key| fields.contains_key(*key))
    {
        return Err(Fault::Invalid);
    }
    fields.insert("v".into(), 1.into());
    fields.insert("type".into(), verb.into());
    fields.insert("req_id".into(), id.into());
    let mut frame = Zeroizing::new(serde_json::to_vec(&fields).map_err(|_| Fault::Invalid)?);
    if frame.len() > MAX_REQUEST {
        return Err(Fault::Oversized);
    }
    frame.push(b'\n');
    Ok(frame)
}

// Unlike Option<T>, a present null must not be interpreted as absence.
fn present<'de, D, T>(d: D) -> Result<Option<T>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    T::deserialize(d).map(Some)
}

#[derive(Deserialize)]
struct Header<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
    #[serde(default, deserialize_with = "present")]
    req_id: Option<String>,
    #[serde(borrow, default, deserialize_with = "present")]
    sig: Option<&'a RawValue>,
}

/// Public signing key and policy only. The client never possesses a signer.
#[derive(Clone)]
pub struct SignatureGate {
    public: [u8; 32],
    require_signed: bool,
}

impl SignatureGate {
    pub fn new(public_hex: &str, require_signed: bool) -> Result<Self, Fault> {
        let mut public = [0; 32];
        hex::decode_to_slice(public_hex, &mut public).map_err(|_| Fault::Invalid)?;
        Ok(Self {
            public,
            require_signed,
        })
    }

    /// Returns the request ID for a validated response, None for a push.
    /// Java signs the entire original line with exactly 128 ASCII zeroes in
    /// the top-level slot. Nested fields must never select the signing slot.
    pub fn verify(&self, line: &mut [u8]) -> Result<Option<String>, Fault> {
        if line.len() > MAX_RESPONSE {
            return Err(Fault::Oversized);
        }
        // serde's ignored fields can skip UTF-8 validation. Validate the
        // complete frame before dispatch, including text outside the header.
        let text = std::str::from_utf8(line).map_err(|_| Fault::Invalid)?;
        // A derived struct also accepts a JSON array in field order. The
        // protocol only permits object envelopes with named routing fields.
        if !text.trim_start().starts_with('{') {
            return Err(Fault::Invalid);
        }
        let Header { kind, req_id, sig } =
            serde_json::from_str(text).map_err(|_| Fault::Invalid)?;
        if kind.is_empty()
            || req_id
                .as_ref()
                .is_some_and(|s| s.is_empty() || s.len() > 256)
        {
            return Err(Fault::Invalid);
        }
        let Some(raw) = sig else {
            return if self.require_signed {
                Err(Fault::Signature)
            } else {
                Ok(req_id)
            };
        };
        let raw = raw.get().as_bytes();
        let start = raw.as_ptr() as usize - line.as_ptr() as usize;
        if raw.len() != 130
            || raw[0] != b'"'
            || raw[129] != b'"'
            || !line[..start].ends_with(br#""sig":"#)
            || !raw[1..129]
                .iter()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        {
            return Err(Fault::Signature);
        }
        let mut original = [0u8; 128];
        original.copy_from_slice(&raw[1..129]);
        let mut signature = [0u8; 64];
        hex::decode_to_slice(original, &mut signature).map_err(|_| Fault::Signature)?;
        line[start + 1..start + 129].fill(b'0');
        let verified = UnparsedPublicKey::new(&ED25519, self.public).verify(line, &signature);
        line[start + 1..start + 129].copy_from_slice(&original);
        verified.map_err(|_| Fault::Signature)?;
        Ok(req_id)
    }
}

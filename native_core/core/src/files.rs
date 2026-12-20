//! Bounded file transport. Offer, begin, commit and abort stay in FileApi,
//! where the existing logical operation and recovery identifiers are owned.
//! Only cursor reads and chunk writes are already separately rate-limited by
//! Java. They share the TLS actor, verification and generation checks.

use std::path::PathBuf;

use aws_lc_rs::digest::{Context, SHA256};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use serde::Deserialize;
use serde_json::json;
use tempfile::TempPath;
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt},
};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroizing;

use crate::{Client, Fault, Request};

pub const CHUNK: u32 = 24 * 1024;
const MAX_IN_MEMORY: u32 = 64 * 1024 * 1024;
const MAX_UPLOAD: u32 = 24 * 1024 * 1024;
const BATCH: u32 = 4;

pub struct Scope {
    generation: u32,
    token: Zeroizing<String>,
    file_id: String,
    size: u32,
}

impl Scope {
    pub fn new(generation: u32, token: String, file_id: String, size: u32) -> Result<Self, Fault> {
        let token = Zeroizing::new(token);
        if generation == 0
            || token.is_empty()
            || token.len() > 4096
            || file_id.is_empty()
            || file_id.len() > 512
            || size == 0
        {
            return Err(Fault::Invalid);
        }
        Ok(Self {
            generation,
            token,
            file_id,
            size,
        })
    }

    async fn call(
        &self,
        client: &Client,
        verb: &str,
        fields: serde_json::Value,
    ) -> Result<Reply, TransferError> {
        let request = Request::new(verb.into(), None, fields.to_string())?;
        let line = client.request(self.generation, request).await?;
        if client.generation() != self.generation {
            return Err(Fault::Offline.into());
        }
        let reply: Reply = serde_json::from_str(&line).map_err(|_| Fault::Invalid)?;
        if reply.kind == "error" {
            let code = reply
                .code
                .filter(|code| {
                    !code.is_empty()
                        && code.len() <= 64
                        && code
                            .bytes()
                            .all(|b| b.is_ascii_uppercase() || b == b'_' || b.is_ascii_digit())
                })
                .unwrap_or_else(|| "UNKNOWN".into());
            return Err(TransferError::Server(code));
        }
        Ok(reply)
    }

    fn allow_publish(&self, generation: u32, cancel: &CancellationToken) -> Result<(), Fault> {
        if cancel.is_cancelled() {
            return Err(Fault::Cancelled);
        }
        if self.generation != generation {
            return Err(Fault::Offline);
        }
        Ok(())
    }
}

#[derive(Deserialize)]
struct Reply {
    #[serde(rename = "type")]
    kind: String,
    code: Option<String>,
    received_bytes: Option<u32>,
    transfer_id: Option<String>,
    file_id: Option<String>,
    index: Option<u32>,
    end: Option<bool>,
    data: Option<String>,
    sha256: Option<String>,
}

pub enum TransferError {
    Transport(Fault),
    Server(String),
}

impl From<Fault> for TransferError {
    fn from(value: Fault) -> Self {
        Self::Transport(value)
    }
}

pub struct Progress {
    pub completed: u32,
    pub done: bool,
    /// Empty for a disk destination or upload. A memory consumer receives at
    /// most four protocol windows (384 KiB), independently of total file size.
    pub data: Vec<u8>,
}

struct Upload {
    source: File,
    chunk_size: u32,
    expected: [u8; 32],
}

/// A disk target is a new, application-private staging path. Existing files
/// must never be replaced. TempPath removes an unfinished transfer on drop.
struct Disk {
    output: Option<File>,
    temp: Option<TempPath>,
    destination: PathBuf,
}

impl Disk {
    async fn create(destination: PathBuf) -> Result<Self, Fault> {
        if !destination.is_absolute() {
            return Err(Fault::Invalid);
        }
        let parent = destination.parent().ok_or(Fault::Invalid)?.to_owned();
        let temp = tokio::task::spawn_blocking(move || tempfile::NamedTempFile::new_in(parent))
            .await
            .map_err(|_| Fault::FileIo)?
            .map_err(|_| Fault::FileIo)?;
        let (file, path) = temp.into_parts();
        Ok(Self {
            output: Some(File::from_std(file)),
            temp: Some(path),
            destination,
        })
    }

    async fn write(
        &mut self,
        data: &[u8],
        done: bool,
        allow_publish: impl FnOnce() -> Result<(), Fault>,
    ) -> Result<(), Fault> {
        let output = self.output.as_mut().ok_or(Fault::Invalid)?;
        output.write_all(data).await.map_err(|_| Fault::FileIo)?;
        if done {
            output.flush().await.map_err(|_| Fault::FileIo)?;
            output.sync_data().await.map_err(|_| Fault::FileIo)?;
            drop(self.output.take());
            // Revalidate after the final await. No yield until the no-clobber
            // persist completes. Once admitted, a successful persist wins a
            // race with later cancellation or socket retirement.
            allow_publish()?;
            self.temp
                .take()
                .ok_or(Fault::Invalid)?
                .persist_noclobber(&self.destination)
                .map_err(|_| Fault::FileIo)?;
        }
        Ok(())
    }
}

struct Download {
    transfer_id: String,
    window: u32,
    hash: bool,
    expected: Option<[u8; 32]>,
    disk: Option<Disk>,
}

enum Direction {
    Upload(Upload),
    Download(Download),
}

pub struct Cursor {
    scope: Scope,
    direction: Direction,
    digest: Context,
    position: u32,
    terminal: bool,
}

impl Cursor {
    pub async fn upload(
        scope: Scope,
        source: PathBuf,
        chunk_size: u32,
        received: u32,
        sha256: &str,
    ) -> Result<Self, Fault> {
        Self::open_upload(scope, source, chunk_size, received, sha256, false).await
    }

    /// An ordinary offer has no resume offset. The review digest comes from
    /// the selected stream, whereas the path is a separate picker hint.
    /// Validate the open handle before sending even the first chunk. Keep
    /// hashing bytes actually sent to catch writes during the transfer too.
    pub async fn attachment(scope: Scope, source: PathBuf, sha256: &str) -> Result<Self, Fault> {
        Self::open_upload(scope, source, CHUNK, 0, sha256, true).await
    }

    async fn open_upload(
        scope: Scope,
        source: PathBuf,
        chunk_size: u32,
        received: u32,
        sha256: &str,
        verify_path: bool,
    ) -> Result<Self, Fault> {
        if !source.is_absolute()
            || scope.size > MAX_UPLOAD
            || !(1..=CHUNK).contains(&chunk_size)
            || received > scope.size
            || (received != scope.size && !received.is_multiple_of(chunk_size))
        {
            return Err(Fault::Invalid);
        }
        let mut expected = [0; 32];
        hex::decode_to_slice(sha256, &mut expected).map_err(|_| Fault::Invalid)?;
        let mut source = File::open(source).await.map_err(|_| Fault::FileIo)?;
        let meta = source.metadata().await.map_err(|_| Fault::FileIo)?;
        if !meta.is_file() || meta.len() != u64::from(scope.size) {
            return Err(Fault::FileChanged);
        }
        // Verify the exact file against the original offer even on resume.
        // Consume an accepted prefix locally. Never resend its bytes.
        let mut digest = Context::new(&SHA256);
        let mut prefix = if verify_path { scope.size } else { received };
        let mut buf = vec![0; CHUNK as usize];
        while prefix > 0 {
            let n = prefix.min(CHUNK);
            source
                .read_exact(&mut buf[..n as usize])
                .await
                .map_err(|_| Fault::FileChanged)?;
            digest.update(&buf[..n as usize]);
            prefix -= n;
        }
        if (verify_path || received == scope.size) && digest.clone().finish().as_ref() != expected {
            return Err(Fault::FileChanged);
        }
        if verify_path {
            source.rewind().await.map_err(|_| Fault::FileIo)?;
            digest = Context::new(&SHA256);
        }
        Ok(Self {
            scope,
            position: received,
            digest,
            terminal: false,
            direction: Direction::Upload(Upload {
                source,
                chunk_size,
                expected,
            }),
        })
    }

    pub async fn download(
        scope: Scope,
        transfer_id: String,
        window: u32,
        hash: bool,
        destination: Option<PathBuf>,
        expected: Option<&str>,
    ) -> Result<Self, Fault> {
        if !matches!(window, 1 | 4)
            || transfer_id.is_empty()
            || transfer_id.len() > 128
            || (destination.is_none() && scope.size > MAX_IN_MEMORY)
        {
            return Err(Fault::Invalid);
        }
        let expected = expected
            .map(|value| {
                let mut digest = [0; 32];
                hex::decode_to_slice(value, &mut digest).map_err(|_| Fault::Invalid)?;
                Ok::<_, Fault>(digest)
            })
            .transpose()?;
        let disk = match destination {
            Some(path) => Some(Disk::create(path).await?),
            None => None,
        };
        Ok(Self {
            scope,
            position: 0,
            digest: Context::new(&SHA256),
            terminal: false,
            direction: Direction::Download(Download {
                transfer_id,
                window,
                hash,
                expected,
                disk,
            }),
        })
    }

    /// One FFI roundtrip for up to four exchanges. Only a new offer/begin
    /// can reopen a failed cursor. A lost acknowledgement is ambiguous.
    pub async fn advance(
        &mut self,
        client: &Client,
        cancel: &CancellationToken,
    ) -> Result<Progress, TransferError> {
        if self.terminal {
            return Err(Fault::Invalid.into());
        }
        self.terminal = true;
        if self.scope.generation != client.generation() {
            return Err(Fault::Offline.into());
        }
        let mut data = Vec::new();
        for _ in 0..BATCH {
            if self.position == self.scope.size {
                break;
            }
            tokio::select! {
                biased;
                _ = cancel.cancelled() => return Err(Fault::Cancelled.into()),
                result = self.exchange(client, cancel, &mut data) => result?,
            }
        }
        self.terminal = self.position == self.scope.size;
        Ok(Progress {
            completed: self.position,
            done: self.terminal,
            data,
        })
    }

    async fn exchange(
        &mut self,
        client: &Client,
        cancel: &CancellationToken,
        data: &mut Vec<u8>,
    ) -> Result<(), TransferError> {
        let scope = &self.scope;
        let remaining = scope.size - self.position;
        match &mut self.direction {
            Direction::Upload(upload) => {
                let n = upload.chunk_size.min(remaining);
                let mut block = vec![0; n as usize];
                upload
                    .source
                    .read_exact(&mut block)
                    .await
                    .map_err(|_| Fault::FileChanged)?;
                self.digest.update(&block);
                if n == remaining
                    && (self.digest.clone().finish().as_ref() != upload.expected
                        || upload
                            .source
                            .metadata()
                            .await
                            .map_err(|_| Fault::FileIo)?
                            .len()
                            != u64::from(scope.size))
                {
                    return Err(Fault::FileChanged.into());
                }
                let reply = scope
                    .call(
                        client,
                        "file_chunk",
                        json!({
                            "file_id": scope.file_id, "index": self.position / upload.chunk_size,
                            "session_token": scope.token.as_str(), "data": STANDARD.encode(block)
                        }),
                    )
                    .await?;
                if reply.kind != "file_chunk_ok" || reply.received_bytes != Some(self.position + n)
                {
                    return Err(Fault::Invalid.into());
                }
                self.position += n;
            }
            Direction::Download(download) => {
                let n = remaining.min(CHUNK * download.window);
                let done = n == remaining;
                let index = self.position / CHUNK;
                let reply = scope
                    .call(
                        client,
                        "file_read",
                        json!({
                            "transfer_id": download.transfer_id, "index": index,
                            "window": download.window, "session_token": scope.token.as_str()
                        }),
                    )
                    .await?;
                let block = decode_block(
                    &reply,
                    &scope.file_id,
                    &download.transfer_id,
                    index,
                    done,
                    n,
                )?;
                self.digest.update(&block);
                if done {
                    // The file endpoint and the original media message have
                    // independent commitments. Check both before publication.
                    let digest = self.digest.clone().finish();
                    if download
                        .expected
                        .is_some_and(|expected| digest.as_ref() != expected)
                        || (download.hash && reply.sha256.as_deref() != Some(&hex::encode(digest)))
                    {
                        return Err(Fault::Integrity.into());
                    }
                }
                if let Some(disk) = &mut download.disk {
                    disk.write(&block, done, || {
                        scope.allow_publish(client.generation(), cancel)
                    })
                    .await?;
                } else {
                    data.extend_from_slice(&block);
                }
                self.position += n;
            }
        }
        Ok(())
    }
}

fn decode_block(
    reply: &Reply,
    file_id: &str,
    transfer: &str,
    index: u32,
    done: bool,
    n: u32,
) -> Result<Vec<u8>, Fault> {
    let encoded = reply.data.as_deref().ok_or(Fault::Invalid)?;
    if reply.kind != "file_data"
        || reply.file_id.as_deref() != Some(file_id)
        || reply.transfer_id.as_deref() != Some(transfer)
        || reply.index != Some(index)
        || reply.end != Some(done)
        || encoded.len() != n.div_ceil(3) as usize * 4
    {
        return Err(Fault::Invalid);
    }
    let bytes = STANDARD.decode(encoded).map_err(|_| Fault::Invalid)?;
    if bytes.len() != n as usize {
        return Err(Fault::Invalid);
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn scope(size: u32) -> Scope {
        Scope::new(1, "fixture".into(), "file".into(), size).unwrap()
    }

    #[test]
    fn only_a_matching_complete_chunk_is_accepted() {
        let valid = json!({"type":"file_data","data":"YWJj","index":4,
            "end":true,"file_id":"file","transfer_id":"transfer"});
        let parse = |value| {
            let reply: Reply = serde_json::from_value(value).unwrap();
            decode_block(&reply, "file", "transfer", 4, true, 3)
        };
        assert_eq!(parse(valid.clone()).unwrap(), b"abc");
        for (key, wrong) in [
            ("type", json!("wrong")),
            ("data", json!("YQ==")),
            ("data", json!("!!!!")),
            ("data", json!("YWJjZA==")),
            ("file_id", json!("other")),
            ("transfer_id", json!("other")),
            ("index", json!(5)),
            ("end", json!(false)),
        ] {
            let mut input = valid.clone();
            input[key] = wrong;
            assert_eq!(parse(input), Err(Fault::Invalid));
        }
    }

    #[tokio::test]
    async fn disk_cancellation_and_no_clobber() {
        let dir = tempfile::tempdir().unwrap();
        let output = dir.path().join("download");
        let mut disk = Disk::create(output.clone()).await.unwrap();
        disk.write(b"partial", false, || panic!("partial publication"))
            .await
            .unwrap();
        assert!(!output.exists());
        drop(disk);
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 0);
        let mut disk = Disk::create(output.clone()).await.unwrap();
        disk.write(b"new", true, || Ok(())).await.unwrap();
        let mut another = Disk::create(output.clone()).await.unwrap();
        assert_eq!(
            another.write(b"replacement", true, || Ok(())).await,
            Err(Fault::FileIo)
        );
        drop(another);
        assert_eq!(std::fs::read(output).unwrap(), b"new");
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
    }

    #[tokio::test]
    async fn disk_rechecks_generation_and_cancel_after_sync() {
        let dir = tempfile::tempdir().unwrap();
        let output = dir.path().join("download");
        let source = scope(3);
        for (generation, cancelled, reason) in [
            (0, false, Fault::Offline),
            (2, false, Fault::Offline),
            (1, true, Fault::Cancelled),
        ] {
            let token = CancellationToken::new();
            source.allow_publish(1, &token).unwrap();
            let mut disk = Disk::create(output.clone()).await.unwrap();
            let temp = disk.temp.as_ref().unwrap().to_path_buf();
            let result = disk
                .write(b"new", true, || {
                    // This hook runs with all data flushed but still private.
                    assert_eq!(std::fs::read(&temp).unwrap(), b"new");
                    assert!(!output.exists());
                    if cancelled {
                        token.cancel();
                    }
                    source.allow_publish(generation, &token)
                })
                .await;
            assert_eq!(result, Err(reason));
            drop(disk);
            assert!(!output.exists());
            assert!(!temp.exists());
        }
        let mut disk = Disk::create(output.clone()).await.unwrap();
        let token = CancellationToken::new();
        disk.write(b"new", true, || source.allow_publish(1, &token))
            .await
            .unwrap();
        token.cancel();
        drop(disk);
        assert_eq!(std::fs::read(output).unwrap(), b"new");
    }

    #[tokio::test]
    async fn attachment_proves_the_selected_stream_before_first_exchange() {
        let directory = tempfile::tempdir().unwrap();
        let path = directory.path().join("draft.txt");
        let mut data = vec![b'a'; CHUNK as usize + 1];
        let sha = hex::encode(aws_lc_rs::digest::digest(&SHA256, &data));
        let size = data.len() as u32;
        std::fs::write(&path, &data).unwrap();
        let mut cursor = Cursor::attachment(scope(size), path.clone(), &sha)
            .await
            .unwrap();
        assert_eq!(cursor.position, 0);
        let Direction::Upload(upload) = &mut cursor.direction else {
            panic!("expected upload")
        };
        assert_eq!(upload.source.stream_position().await.unwrap(), 0);
        drop(cursor);
        *data.last_mut().unwrap() = b'b';
        std::fs::write(&path, &data).unwrap();
        assert!(matches!(
            Cursor::attachment(scope(size), path.clone(), &sha).await,
            Err(Fault::FileChanged)
        ));
        assert!(matches!(
            Cursor::attachment(scope(MAX_UPLOAD + 1), path.clone(), &sha).await,
            Err(Fault::Invalid)
        ));
        assert!(matches!(
            Cursor::attachment(scope(size), "relative.txt".into(), &sha).await,
            Err(Fault::Invalid)
        ));
    }

    #[tokio::test]
    async fn resumed_upload_checks_size_offset_and_full_digest() {
        let file = tempfile::NamedTempFile::new().unwrap();
        std::fs::write(file.path(), b"abcdef").unwrap();
        let sha = hex::encode(aws_lc_rs::digest::digest(&SHA256, b"abcdef"));
        let upload =
            |size, offset| Cursor::upload(scope(size), file.path().into(), 3, offset, &sha);
        assert!(upload(6, 3).await.is_ok());
        assert!(upload(6, 6).await.is_ok());
        assert!(matches!(upload(6, 2).await, Err(Fault::Invalid)));
        assert!(matches!(upload(6, 7).await, Err(Fault::Invalid)));
        assert!(matches!(upload(5, 0).await, Err(Fault::FileChanged)));
        std::fs::write(file.path(), b"abcdefg").unwrap();
        assert!(matches!(upload(6, 3).await, Err(Fault::FileChanged)));
        std::fs::write(file.path(), b"abcdeg").unwrap();
        assert!(matches!(upload(6, 6).await, Err(Fault::FileChanged)));
    }

    #[tokio::test]
    async fn rejects_invalid_window_and_large_memory_destination() {
        for (size, window) in [(1, 0), (1, 5), (MAX_IN_MEMORY + 1, 1)] {
            assert!(matches!(
                Cursor::download(scope(size), "test".into(), window, true, None, None).await,
                Err(Fault::Invalid)
            ));
        }
    }
}

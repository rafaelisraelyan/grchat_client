//! FRB owns the process-wide runtime. Each opaque handle owns one cancellable
//! supervisor and a bounded inbox, never a global account/session registry.
use flutter_rust_bridge::frb;
use grchat_core::{
    files::{Cursor, Scope, TransferError},
    sync::{HistoryPlan, Listing, ReadPlan, SyncRequest, Target},
    Client, Endpoint, Event, Fault, Request,
};
use std::sync::Arc;
use tokio::sync::Mutex;
use tokio_util::sync::CancellationToken;

#[frb(opaque)]
pub struct Transport {
    client: Arc<Client>,
}

#[derive(Clone, Copy, Debug)]
pub enum TransportFault {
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

impl From<Fault> for TransportFault {
    fn from(value: Fault) -> Self {
        match value {
            Fault::Invalid => Self::Invalid,
            Fault::Oversized => Self::Oversized,
            Fault::Signature => Self::Signature,
            Fault::Offline => Self::Offline,
            Fault::Network => Self::Network,
            Fault::Tls => Self::Tls,
            Fault::TimedOut => Self::TimedOut,
            Fault::Cancelled => Self::Cancelled,
            Fault::Duplicate => Self::Duplicate,
            Fault::Ambiguous => Self::Ambiguous,
            Fault::Busy => Self::Busy,
            Fault::Overflow => Self::Overflow,
            Fault::Shutdown => Self::Shutdown,
            Fault::FileIo => Self::FileIo,
            Fault::FileChanged => Self::FileChanged,
            Fault::Integrity => Self::Integrity,
        }
    }
}

pub enum TransportKind {
    Connecting,
    Connected,
    Disconnected,
    Reply,
    Push,
    Rejected,
}

pub enum NativeListing {
    Communities,
    Dialogs,
}

pub enum NativeTarget {
    Channel,
    Dialog,
}

pub struct HistoryStep {
    pub limit: u32,
    pub before_id: Option<String>,
}

#[frb(opaque)]
pub struct NativeHistoryPlan {
    generation: u32,
    client: Arc<Client>,
    plan: Mutex<HistoryPlan>,
}

impl NativeHistoryPlan {
    /// Only called for split pages. No network or blocking lock here.
    #[frb(sync)]
    pub fn advance(&self, ids: Option<Vec<String>>) -> Result<Option<HistoryStep>, TransportFault> {
        if self.client.generation() != self.generation {
            return Err(TransportFault::Offline);
        }
        let mut plan = self.plan.try_lock().map_err(|_| TransportFault::Busy)?;
        Ok(plan.advance(ids)?.map(|page| HistoryStep {
            limit: page.limit,
            before_id: page.before,
        }))
    }
}

/// Half-open indices into the application's immutable scope snapshot.
pub struct ReadWindow {
    pub start: u32,
    pub end: u32,
}

#[frb(opaque)]
pub struct NativeReadPlan {
    generation: u32,
    client: Arc<Client>,
    plan: Mutex<ReadPlan>,
}

impl NativeReadPlan {
    #[frb(sync)]
    pub fn next_window(&self) -> Result<Option<ReadWindow>, TransportFault> {
        if self.client.generation() != self.generation {
            return Err(TransportFault::Offline);
        }
        let mut plan = self.plan.try_lock().map_err(|_| TransportFault::Busy)?;
        Ok(plan.next().map(|range| ReadWindow {
            start: range.start,
            end: range.end,
        }))
    }
}

pub struct TransportEvent {
    pub kind: TransportKind,
    pub generation: u32,
    pub ticket: Option<u32>,
    pub line: Option<String>,
    pub fault: Option<TransportFault>,
}

impl From<Event> for TransportEvent {
    fn from(event: Event) -> Self {
        let (kind, generation, ticket, line, fault) = match event {
            Event::Connecting => (TransportKind::Connecting, 0, None, None, None),
            Event::Connected { generation } => {
                (TransportKind::Connected, generation, None, None, None)
            }
            Event::Disconnected { generation, reason } => (
                TransportKind::Disconnected,
                generation,
                None,
                None,
                Some(reason.into()),
            ),
            Event::Envelope {
                generation,
                ticket,
                line,
            } => (
                if ticket.is_some() {
                    TransportKind::Reply
                } else {
                    TransportKind::Push
                },
                generation,
                ticket,
                Some(line),
                None,
            ),
            Event::Rejected {
                generation,
                ticket,
                reason,
            } => (
                TransportKind::Rejected,
                generation,
                Some(ticket),
                None,
                Some(reason.into()),
            ),
        };
        Self {
            kind,
            generation,
            ticket,
            line,
            fault,
        }
    }
}

pub async fn open_transport(
    host: String,
    port: u16,
    public_key: String,
    require_signed: bool,
    fixture_ca_pem: Option<Vec<u8>>,
    max_queued: u32,
) -> Result<Transport, TransportFault> {
    let endpoint = Endpoint::new(
        host,
        port,
        &public_key,
        require_signed,
        fixture_ca_pem.as_deref(),
    )?;
    Ok(Transport {
        client: Arc::new(Client::start(endpoint, max_queued as usize)?),
    })
}

impl Transport {
    /// Atomic liveness check for a delayed Dart consumer. No lock or I/O.
    #[frb(sync)]
    pub fn live_generation(&self) -> u32 {
        self.client.generation()
    }

    /// Nonblocking. Returns the local ticket before a response can enter Dart.
    #[frb(sync)]
    pub fn submit(
        &self,
        generation: u32,
        verb: String,
        req_id: Option<String>,
        fields: String,
    ) -> Result<u32, TransportFault> {
        let request = Request::new(verb, req_id, fields)?;
        Ok(self.client.submit(generation, request)?)
    }

    #[frb(sync)]
    pub fn submit_login(
        &self,
        generation: u32,
        login: String,
        password: String,
    ) -> Result<u32, TransportFault> {
        let request = SyncRequest::login(login, password)?;
        Ok(self.client.submit_sync(generation, request)?)
    }

    #[frb(sync)]
    pub fn submit_listing(
        &self,
        generation: u32,
        token: String,
        listing: NativeListing,
    ) -> Result<u32, TransportFault> {
        let listing = match listing {
            NativeListing::Communities => Listing::Communities,
            NativeListing::Dialogs => Listing::Dialogs,
        };
        let request = SyncRequest::listing(token, listing)?;
        Ok(self.client.submit_sync(generation, request)?)
    }

    #[frb(sync)]
    pub fn submit_reads(
        &self,
        generation: u32,
        token: String,
        keys: Vec<String>,
        mark: Option<String>,
    ) -> Result<u32, TransportFault> {
        let request = SyncRequest::reads(token, keys, mark)?;
        Ok(self.client.submit_sync(generation, request)?)
    }

    #[frb(sync)]
    pub fn read_plan(&self, generation: u32, count: u32) -> Result<NativeReadPlan, TransportFault> {
        if generation == 0 || self.client.generation() != generation {
            return Err(TransportFault::Offline);
        }
        Ok(NativeReadPlan {
            generation,
            client: self.client.clone(),
            plan: Mutex::new(ReadPlan::new(count)),
        })
    }

    #[frb(sync)]
    pub fn submit_history(
        &self,
        generation: u32,
        token: String,
        target: NativeTarget,
        target_id: String,
        limit: u32,
        before_id: Option<String>,
    ) -> Result<u32, TransportFault> {
        let target = match target {
            NativeTarget::Channel => Target::Channel(target_id),
            NativeTarget::Dialog => Target::Dialog(target_id),
        };
        let request = SyncRequest::history(token, target, limit, before_id)?;
        Ok(self.client.submit_sync(generation, request)?)
    }

    #[frb(sync)]
    pub fn split_history(
        &self,
        generation: u32,
        limit: u32,
        before_id: Option<String>,
    ) -> Result<NativeHistoryPlan, TransportFault> {
        if generation == 0 || self.client.generation() != generation {
            return Err(TransportFault::Offline);
        }
        Ok(NativeHistoryPlan {
            generation,
            client: self.client.clone(),
            plan: Mutex::new(HistoryPlan::start(limit, before_id)?),
        })
    }

    #[frb(sync)]
    pub fn cancel(&self, generation: u32, ticket: u32) -> Result<(), TransportFault> {
        Ok(self.client.cancel(generation, ticket)?)
    }

    pub async fn next_batch(&self) -> Vec<TransportEvent> {
        self.client
            .next_batch()
            .await
            .into_iter()
            .map(Into::into)
            .collect()
    }

    pub async fn close(&self) {
        self.client.close().await;
    }

    pub async fn start_upload(
        &self,
        scope: TransferScope,
        path: String,
        chunk_size: u32,
        received: u32,
        sha256: String,
    ) -> Result<NativeTransfer, TransportFault> {
        let scope = checked_scope(&self.client, scope)?;
        let cursor = Cursor::upload(scope, path.into(), chunk_size, received, &sha256).await?;
        Ok(wrap_transfer(self.client.clone(), cursor))
    }

    pub async fn start_attachment(
        &self,
        scope: TransferScope,
        path: String,
        sha256: String,
    ) -> Result<NativeTransfer, TransportFault> {
        let scope = checked_scope(&self.client, scope)?;
        let cursor = Cursor::attachment(scope, path.into(), &sha256).await?;
        Ok(wrap_transfer(self.client.clone(), cursor))
    }

    pub async fn start_download(
        &self,
        scope: TransferScope,
        transfer_id: String,
        window: u32,
        hash: bool,
        path: Option<String>,
        expected_sha256: Option<String>,
    ) -> Result<NativeTransfer, TransportFault> {
        let scope = checked_scope(&self.client, scope)?;
        let cursor = Cursor::download(
            scope,
            transfer_id,
            window,
            hash,
            path.map(Into::into),
            expected_sha256.as_deref(),
        )
        .await?;
        Ok(wrap_transfer(self.client.clone(), cursor))
    }
}

pub struct TransferScope {
    pub generation: u32,
    pub token: String,
    pub file_id: String,
    pub size: u32,
}

fn checked_scope(client: &Client, scope: TransferScope) -> Result<Scope, TransportFault> {
    if scope.generation != client.generation() {
        return Err(TransportFault::Offline);
    }
    Ok(Scope::new(
        scope.generation,
        scope.token,
        scope.file_id,
        scope.size,
    )?)
}

pub struct TransferBatch {
    pub completed: u32,
    pub done: bool,
    pub data: Vec<u8>,
    pub server_error: Option<String>,
}

#[frb(opaque)]
pub struct NativeTransfer {
    client: Arc<Client>,
    cursor: Mutex<Option<Cursor>>,
    stop: CancellationToken,
}

fn wrap_transfer(client: Arc<Client>, cursor: Cursor) -> NativeTransfer {
    NativeTransfer {
        client,
        cursor: Mutex::new(Some(cursor)),
        stop: CancellationToken::new(),
    }
}

impl NativeTransfer {
    #[frb(sync)]
    pub fn cancel(&self) {
        self.stop.cancel();
    }

    pub async fn advance(&self) -> Result<TransferBatch, TransportFault> {
        let mut cursor = self.cursor.try_lock().map_err(|_| TransportFault::Busy)?;
        let mut active = cursor.take().ok_or(TransportFault::Invalid)?;
        match active.advance(&self.client, &self.stop).await {
            Ok(progress) => {
                if !progress.done {
                    *cursor = Some(active);
                }
                Ok(TransferBatch {
                    completed: progress.completed,
                    done: progress.done,
                    data: progress.data,
                    server_error: None,
                })
            }
            Err(TransferError::Transport(fault)) => Err(fault.into()),
            Err(TransferError::Server(code)) => Ok(TransferBatch {
                completed: 0,
                done: true,
                data: Vec::new(),
                server_error: Some(code),
            }),
        }
    }

    pub async fn close(&self) {
        self.stop.cancel();
        self.cursor.lock().await.take();
    }
}

#[frb(sync)]
pub fn operation_id() -> String {
    grchat_core::protocol::new_request_id()
}

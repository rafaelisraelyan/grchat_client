use std::{
    sync::{
        Arc,
        atomic::{AtomicU32, Ordering},
    },
    time::Duration,
};
use tokio::{
    sync::{Mutex, OwnedSemaphorePermit, Semaphore, mpsc, oneshot},
    task::JoinHandle,
    time::{Instant, sleep},
};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroizing;

use crate::{
    Endpoint, Fault,
    protocol::MAX_REQUEST,
    socket,
    sync::{Expected, SyncRequest},
};

const MAX_COMMANDS: usize = 128;
const MAX_EVENT_BYTES: usize = 16 * 1024 * 1024;
const MAX_BATCH: usize = 16;
const BACKOFF: [u64; 6] = [1, 2, 5, 10, 15, 30];
pub(crate) const REQUEST_TIMEOUT: Duration = Duration::from_secs(15);

/// Fields are encoded separately so user input can never replace a reserved
/// envelope field. No Debug implementation for data that can contain secrets.
pub struct Request {
    pub(crate) verb: String,
    pub(crate) req_id: Option<String>,
    pub(crate) fields: Zeroizing<String>,
}

impl Request {
    pub fn new(verb: String, req_id: Option<String>, fields: String) -> Result<Self, Fault> {
        let fields = Zeroizing::new(fields);
        if fields.len() > MAX_REQUEST {
            return Err(Fault::Oversized);
        }
        if verb.is_empty()
            || verb.len() > 128
            || req_id
                .as_ref()
                .is_some_and(|id| id.is_empty() || id.len() > 256 || id.starts_with("__ka"))
        {
            return Err(Fault::Invalid);
        }
        Ok(Self {
            verb,
            req_id,
            fields,
        })
    }
}

/// Status, replies and pushes are on one ordered channel. A disconnect
/// retires every outstanding request for its generation, including commands
/// admitted just before the socket failed. Never replay a command.
pub enum Event {
    Connecting,
    Connected {
        generation: u32,
    },
    Disconnected {
        generation: u32,
        reason: Fault,
    },
    Envelope {
        generation: u32,
        ticket: Option<u32>,
        line: String,
    },
    Rejected {
        generation: u32,
        ticket: u32,
        reason: Fault,
    },
}

pub(crate) enum Recipient {
    Application(u32, Expected),
    Internal(oneshot::Sender<Result<String, Fault>>),
}

pub(crate) struct Submission {
    pub generation: u32,
    pub request: Request,
    pub recipient: Recipient,
    pub deadline: Instant,
}

pub(crate) enum Command {
    Submit(Submission),
    Cancel { generation: u32, ticket: u32 },
}

struct Queued {
    event: Event,
    expected: Expected,
    _bytes: Option<OwnedSemaphorePermit>,
}

pub(crate) struct Events {
    output: mpsc::Sender<Queued>,
    bytes: Arc<Semaphore>,
}

impl Events {
    // Never await space here: blocking the socket actor hides a stalled
    // consumer. Overflow retires the socket and sends a reliable control event.
    pub fn try_emit(&self, event: Event) -> Result<(), Fault> {
        self.try_emit_reply(event, Expected::Any)
    }

    pub fn try_emit_reply(&self, event: Event, expected: Expected) -> Result<(), Fault> {
        let bytes = if let Event::Envelope { line, .. } = &event {
            Some(
                self.bytes
                    .clone()
                    .try_acquire_many_owned(line.len() as u32)
                    .map_err(|_| Fault::Overflow)?,
            )
        } else {
            None
        };
        self.output
            .try_send(Queued {
                event,
                expected,
                _bytes: bytes,
            })
            .map_err(|_| Fault::Overflow)
    }

    async fn control(&self, event: Event) -> Result<(), Fault> {
        self.output
            .send(Queued {
                event,
                expected: Expected::Any,
                _bytes: None,
            })
            .await
            .map_err(|_| Fault::Shutdown)
    }
}

/// One supervisor task, one event reader. Calling close stops a pending DNS,
/// TLS handshake, blocked write, retry sleep or full control queue.
pub struct Client {
    generation: Arc<AtomicU32>,
    tickets: AtomicU32,
    commands: mpsc::Sender<Command>,
    inbox: Mutex<mpsc::Receiver<Queued>>,
    stop: CancellationToken,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl Client {
    /// Start inside an existing Tokio runtime. Flutter supplies one via FRB.
    pub fn start(endpoint: Endpoint, max_queued: usize) -> Result<Self, Fault> {
        if !(1..=512).contains(&max_queued) {
            return Err(Fault::Invalid);
        }
        let runtime = tokio::runtime::Handle::try_current().map_err(|_| Fault::Shutdown)?;
        let (commands, rx) = mpsc::channel(MAX_COMMANDS);
        let (output, inbox) = mpsc::channel(max_queued);
        let events = Events {
            output,
            bytes: Arc::new(Semaphore::new(MAX_EVENT_BYTES)),
        };
        let generation = Arc::new(AtomicU32::new(0));
        let stop = CancellationToken::new();
        let cancelled = stop.clone();
        let state = generation.clone();
        let worker = runtime.spawn(async move {
            tokio::select! {
                biased;
                _ = cancelled.cancelled() => {},
                _ = supervise(endpoint, &state, rx, events) => {}
            }
            state.store(0, Ordering::Release);
        });
        Ok(Self {
            generation,
            tickets: AtomicU32::new(1),
            commands,
            inbox: Mutex::new(inbox),
            stop,
            worker: Mutex::new(Some(worker)),
        })
    }

    pub fn generation(&self) -> u32 {
        if self.stop.is_cancelled() {
            0
        } else {
            self.generation.load(Ordering::Acquire)
        }
    }

    fn enqueue(&self, generation: u32, command: Command) -> Result<(), Fault> {
        if generation == 0 || self.generation() != generation {
            return Err(Fault::Offline);
        }
        self.commands.try_send(command).map_err(|e| match e {
            mpsc::error::TrySendError::Full(_) => Fault::Busy,
            mpsc::error::TrySendError::Closed(_) => Fault::Offline,
        })
    }

    /// Nonblocking admission only. All parsing, framing and I/O happen on
    /// the supervisor. The returned local ticket never leaves the client.
    pub fn submit(&self, generation: u32, request: Request) -> Result<u32, Fault> {
        self.submit_sync(
            generation,
            SyncRequest {
                request,
                expected: Expected::Any,
            },
        )
    }

    pub fn submit_sync(&self, generation: u32, command: SyncRequest) -> Result<u32, Fault> {
        let ticket = self
            .tickets
            .try_update(Ordering::Relaxed, Ordering::Relaxed, |n| n.checked_add(1))
            .map_err(|_| Fault::Overflow)?;
        self.enqueue(
            generation,
            Command::Submit(Submission {
                generation,
                request: command.request,
                recipient: Recipient::Application(ticket, command.expected),
                deadline: Instant::now() + REQUEST_TIMEOUT,
            }),
        )?;
        Ok(ticket)
    }

    /// Cancels interest in a reply. This cannot undo a write already admitted.
    pub fn cancel(&self, generation: u32, ticket: u32) -> Result<(), Fault> {
        self.enqueue(generation, Command::Cancel { generation, ticket })
    }

    /// Rust-only operation for the CLI and streaming file engine. Internal
    /// replies are correlated by the same ordered actor, never sent over FFI.
    pub async fn request(&self, generation: u32, request: Request) -> Result<String, Fault> {
        let (tx, rx) = oneshot::channel();
        let deadline = Instant::now() + REQUEST_TIMEOUT;
        self.enqueue(
            generation,
            Command::Submit(Submission {
                generation,
                request,
                recipient: Recipient::Internal(tx),
                deadline,
            }),
        )?;
        tokio::time::timeout_at(deadline, rx)
            .await
            .map_err(|_| Fault::TimedOut)?
            .map_err(|_| Fault::Ambiguous)?
    }

    /// Pull batches on demand. A paused Dart isolate cannot accumulate an
    /// unbounded number of posted messages on its native port.
    pub async fn next_batch(&self) -> Vec<Event> {
        let mut inbox = self.inbox.lock().await;
        let mut events = Vec::new();
        let mut size = 0;
        while events.len() < MAX_BATCH && size < 256 * 1024 {
            let item = if events.is_empty() {
                tokio::select! {
                    biased;
                    _ = self.stop.cancelled() => None,
                    item = inbox.recv() => item,
                }
            } else {
                inbox.try_recv().ok()
            };
            let Some(queued) = item else { break };
            // A stalled consumer may resume after a physical disconnect.
            // Only the disconnect signal may retire that generation now.
            if matches!(&queued.event,
                Event::Envelope { generation, .. } | Event::Rejected { generation, .. }
                if *generation != self.generation())
            {
                continue;
            }
            if let Event::Envelope {
                generation,
                ticket,
                line,
            } = &queued.event
            {
                size += line.len();
                if let Some(ticket) = ticket
                    && let Err(reason) = queued.expected.validate(line)
                {
                    events.push(Event::Rejected {
                        generation: *generation,
                        ticket: *ticket,
                        reason,
                    });
                    continue;
                }
            }
            events.push(queued.event);
        }
        events
    }

    pub async fn close(&self) {
        self.stop.cancel();
        let mut worker = self.worker.lock().await;
        if let Some(task) = worker.as_mut() {
            let _ = task.await;
            *worker = None;
        }
        let mut inbox = self.inbox.lock().await;
        inbox.close();
        while inbox.try_recv().is_ok() {}
    }
}

impl Drop for Client {
    fn drop(&mut self) {
        self.stop.cancel();
    }
}

async fn supervise(
    endpoint: Endpoint,
    state: &AtomicU32,
    mut commands: mpsc::Receiver<Command>,
    events: Events,
) -> Result<(), Fault> {
    let mut counter = 0u32;
    let mut attempt = 0;
    loop {
        events.control(Event::Connecting).await?;
        let (generation, reason) = match endpoint.connect().await {
            Err(reason) => (0, reason),
            Ok(socket) => {
                counter = counter.checked_add(1).ok_or(Fault::Overflow)?;
                attempt = 0;
                let permit = events.output.reserve().await.map_err(|_| Fault::Shutdown)?;
                state.store(counter, Ordering::Release);
                permit.send(Queued {
                    event: Event::Connected {
                        generation: counter,
                    },
                    expected: Expected::Any,
                    _bytes: None,
                });
                let reason = socket::drive(
                    socket,
                    counter,
                    &endpoint.signatures,
                    &mut commands,
                    &events,
                )
                .await
                .err()
                .unwrap_or(Fault::Network);
                state.store(0, Ordering::Release);
                (counter, reason)
            }
        };
        // Stale commands already admitted for this socket cannot be replayed.
        // Producers racing with teardown are checked by generation in drive().
        while commands.try_recv().is_ok() {}
        tracing::debug!(generation, ?reason, "transport disconnected");
        events
            .control(Event::Disconnected { generation, reason })
            .await?;
        sleep(Duration::from_secs(BACKOFF[attempt])).await;
        attempt = (attempt + 1).min(BACKOFF.len() - 1);
    }
}

//! Single owner for one TLS session. Nothing in this module can see another
//! socket's requests or queue. Selection cancels reads, never a partial write.

use std::{
    collections::{HashMap, HashSet},
    time::Duration,
};
use tokio::{
    io::{AsyncRead, AsyncReadExt, AsyncWrite, AsyncWriteExt},
    sync::mpsc,
    time::{Instant, sleep_until, timeout_at},
};
use tokio_util::sync::CancellationToken;
use zeroize::Zeroizing;

use crate::{
    Event, Fault,
    client::{Command, Events, REQUEST_TIMEOUT, Recipient, Submission},
    protocol::{Lines, SignatureGate, encode, new_request_id},
};

const KEEPALIVE: Duration = Duration::from_secs(45);
const MAX_PENDING: usize = 128;
const MAX_WRITES: usize = 64;
struct Frame {
    bytes: Zeroizing<Vec<u8>>,
    deadline: Instant,
    cancelled: CancellationToken,
}

struct Pending {
    recipient: Recipient,
    deadline: Instant,
    explicit: bool,
    cancelled: CancellationToken,
}

struct Router<'a> {
    generation: u32,
    events: &'a Events,
    signatures: &'a SignatureGate,
    pending: HashMap<String, Pending>,
    // Don't let a late response to an expired explicit ID satisfy a new
    // request. Generated UUIDs are unique and never require a tombstone.
    retired: HashSet<String>,
    heartbeat: Option<(String, Instant)>,
    ping_at: Instant,
    writes: mpsc::Sender<Frame>,
}

impl Router<'_> {
    fn deliver(&self, recipient: Recipient, result: Result<String, Fault>) -> Result<(), Fault> {
        match recipient {
            Recipient::Application(ticket, expected) => self.events.try_emit_reply(
                match result {
                    Ok(line) => Event::Envelope {
                        generation: self.generation,
                        ticket: Some(ticket),
                        line,
                    },
                    Err(reason) => Event::Rejected {
                        generation: self.generation,
                        ticket,
                        reason,
                    },
                },
                expected,
            ),
            Recipient::Internal(tx) => {
                let _ = tx.send(result);
                Ok(())
            }
        }
    }

    fn submit(&mut self, call: Submission) -> Result<(), Fault> {
        let Submission {
            generation,
            request,
            recipient,
            deadline,
        } = call;
        if generation != self.generation {
            // The disconnect for its generation has already retired the ticket.
            return Ok(());
        }
        if matches!(&recipient, Recipient::Internal(tx) if tx.is_closed()) {
            return Ok(());
        }
        let explicit = request.req_id.is_some();
        let id = request.req_id.unwrap_or_else(new_request_id);
        let frame = if deadline <= Instant::now() {
            Err(Fault::TimedOut)
        } else if self.pending.contains_key(&id) {
            Err(Fault::Duplicate)
        } else if self.retired.contains(&id) {
            Err(Fault::Ambiguous)
        } else if self.pending.len() >= MAX_PENDING {
            Err(Fault::Busy)
        } else {
            encode(&request.verb, &id, &request.fields)
        };
        let frame = match frame {
            Ok(frame) => frame,
            Err(error) => return self.deliver(recipient, Err(error)),
        };
        let cancelled = CancellationToken::new();
        if self
            .writes
            .try_send(Frame {
                bytes: frame,
                deadline,
                cancelled: cancelled.clone(),
            })
            .is_err()
        {
            return self.deliver(recipient, Err(Fault::Busy));
        }
        self.pending.insert(
            id,
            Pending {
                recipient,
                deadline,
                explicit,
                cancelled,
            },
        );
        Ok(())
    }

    fn retire(&mut self, id: String, reason: Fault) -> Result<(), Fault> {
        if let Some(pending) = self.pending.remove(&id) {
            pending.cancelled.cancel();
            self.deliver(pending.recipient, Err(reason))?;
            if pending.explicit {
                self.retired.insert(id);
                if self.retired.len() >= MAX_PENDING {
                    return Err(Fault::Overflow);
                }
            }
        }
        Ok(())
    }

    fn command(&mut self, command: Command) -> Result<(), Fault> {
        match command {
            Command::Submit(call) => self.submit(call),
            Command::Cancel { generation, ticket } => {
                if generation == self.generation
                    && let Some(id) = self.pending.iter().find_map(|(id, pending)| {
                        matches!(pending.recipient, Recipient::Application(n, _) if n == ticket)
                            .then(|| id.clone())
                    })
                {
                    self.retire(id, Fault::Cancelled)?;
                }
                Ok(())
            }
        }
    }

    fn route(&mut self, line: &mut [u8]) -> Result<(), Fault> {
        // Verification and routing are deliberately serial on a single socket.
        // Never fan out verification jobs or reconstruct the signed JSON.
        let id = match self.signatures.verify(line) {
            Ok(id) => id,
            Err(reason) => {
                tracing::debug!(?reason, "invalid envelope dropped");
                return Ok(());
            }
        };
        let Some(id) = id else {
            let line = String::from_utf8(line.to_vec()).map_err(|_| Fault::Invalid)?;
            return self.events.try_emit(Event::Envelope {
                generation: self.generation,
                ticket: None,
                line,
            });
        };
        if self.heartbeat.as_ref().is_some_and(|(key, _)| key == &id) {
            self.heartbeat = None;
            return Ok(());
        }
        if let Some(pending) = self.pending.remove(&id) {
            let result = if pending.deadline <= Instant::now() {
                Err(Fault::TimedOut)
            } else {
                String::from_utf8(line.to_vec()).map_err(|_| Fault::Invalid)
            };
            self.deliver(pending.recipient, result)?;
        } else {
            // A late reply is never an unsolicited push (it may contain
            // credentials). Only the exact expired correlation ID is retired.
            self.retired.remove(&id);
        }
        Ok(())
    }

    fn deadline(&self) -> Instant {
        let heartbeat = self
            .heartbeat
            .as_ref()
            .map_or(self.ping_at, |(_, time)| *time);
        self.pending
            .values()
            .map(|p| p.deadline)
            .fold(heartbeat, Instant::min)
    }

    fn timer(&mut self) -> Result<(), Fault> {
        let now = Instant::now();
        if self
            .heartbeat
            .as_ref()
            .is_some_and(|(_, deadline)| *deadline <= now)
        {
            return Err(Fault::TimedOut);
        }
        if self.ping_at <= now {
            let id = format!("__ka{}", new_request_id());
            self.writes
                .try_send(Frame {
                    bytes: encode("ping", &id, "{}")?,
                    deadline: now + REQUEST_TIMEOUT,
                    cancelled: CancellationToken::new(),
                })
                .map_err(|_| Fault::Overflow)?;
            self.heartbeat = Some((id, now + REQUEST_TIMEOUT));
            self.ping_at = now + KEEPALIVE;
        }
        let expired: Vec<_> = self
            .pending
            .iter()
            .filter(|(_, pending)| pending.deadline <= now)
            .map(|(id, _)| id.clone())
            .collect();
        for id in expired {
            self.retire(id, Fault::TimedOut)?;
        }
        Ok(())
    }
}

async fn write_frames(
    mut writer: impl AsyncWrite + Unpin,
    mut frames: mpsc::Receiver<Frame>,
) -> Result<(), Fault> {
    while let Some(frame) = frames.recv().await {
        // Never start an expired or cancelled queued write. If a partial write
        // times out, retire the socket so the next frame cannot corrupt JSONL.
        if frame.cancelled.is_cancelled() || frame.deadline <= Instant::now() {
            continue;
        }
        timeout_at(frame.deadline, async {
            writer.write_all(&frame.bytes).await?;
            writer.flush().await
        })
        .await
        .map_err(|_| Fault::TimedOut)?
        .map_err(|_| Fault::Network)?;
    }
    Err(Fault::Shutdown)
}

pub(crate) async fn drive(
    stream: impl AsyncRead + AsyncWrite + Unpin,
    generation: u32,
    signatures: &SignatureGate,
    commands: &mut mpsc::Receiver<Command>,
    events: &Events,
) -> Result<(), Fault> {
    let (mut reader, writer) = tokio::io::split(stream);
    let (writes, frames) = mpsc::channel(MAX_WRITES);
    let writer = write_frames(writer, frames);
    tokio::pin!(writer);
    let mut router = Router {
        generation,
        events,
        signatures,
        pending: HashMap::new(),
        retired: HashSet::new(),
        heartbeat: None,
        ping_at: Instant::now() + KEEPALIVE,
        writes,
    };
    let mut lines = Lines::default();
    let mut chunk = [0u8; 8192];
    let mut partial_deadline: Option<Instant> = None;
    loop {
        let mut deadline = router.deadline();
        if let Some(limit) = partial_deadline {
            deadline = deadline.min(limit);
        }
        tokio::select! {
            result = &mut writer => return result,
            _ = sleep_until(deadline) => {
                if partial_deadline.is_some_and(|time| time <= Instant::now()) {
                    return Err(Fault::TimedOut);
                }
                router.timer()?;
            }
            command = commands.recv() => router.command(command.ok_or(Fault::Shutdown)?)?,
            result = reader.read(&mut chunk) => {
                let len = result.map_err(|_| Fault::Network)?;
                if len == 0 { return Err(Fault::Network); }
                lines.feed(&chunk[..len], |line| router.route(line))?;
                if !lines.incomplete() {
                    partial_deadline = None;
                } else if partial_deadline.is_none() || chunk[..len].contains(&b'\n') {
                    partial_deadline = Some(Instant::now() + REQUEST_TIMEOUT);
                }
            }
        }
    }
}

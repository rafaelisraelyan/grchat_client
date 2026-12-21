use grchat_core::{Client, Endpoint, Fault, Request};

const KEY: &str = "1111111111111111111111111111111111111111111111111111111111111111";

#[test]
fn rejects_malformed_parameters_and_remote_test_ca() {
    assert!(matches!(
        Endpoint::new("host".into(), 0, KEY, false, None),
        Err(Fault::Invalid)
    ));
    assert!(matches!(
        Endpoint::new("host".into(), 443, "bad", false, None),
        Err(Fault::Invalid)
    ));
    assert!(matches!(
        Endpoint::new("test.invalid".into(), 443, KEY, false, Some(b"x")),
        Err(Fault::Invalid)
    ));
    assert!(matches!(
        Request::new("ping".into(), Some("__ka5".into()), "{}".into()),
        Err(Fault::Invalid)
    ));
    assert!(matches!(
        Request::new("ping".into(), None, "a".repeat(65537)),
        Err(Fault::Oversized)
    ));
    #[cfg(not(all(feature = "fixture-ca", debug_assertions)))]
    assert!(matches!(
        Endpoint::new("127.0.0.1".into(), 443, KEY, false, Some(b"x")),
        Err(Fault::Invalid)
    ));
}

#[test]
fn absence_of_runtime_is_an_error_not_a_panic() {
    let endpoint = Endpoint::new("127.0.0.1".into(), 443, KEY, false, None).unwrap();
    assert!(matches!(Client::start(endpoint, 1), Err(Fault::Shutdown)));
}

#[tokio::test]
async fn close_interrupts_handshake_and_waiting_poll() {
    use std::time::Duration;
    use tokio::{net::TcpListener, time::timeout};

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let endpoint = Endpoint::new("127.0.0.1".into(), port, KEY, false, None).unwrap();
    let client = Client::start(endpoint, 1).unwrap();
    let request = Request::new("ping".into(), None, "{}".into()).unwrap();
    assert_eq!(client.submit(1, request), Err(Fault::Offline));
    let _peer = timeout(Duration::from_secs(3), listener.accept())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(client.next_batch().await.len(), 1);
    timeout(Duration::from_secs(1), async {
        let (events, (), ()) = tokio::join!(client.next_batch(), client.close(), client.close());
        assert!(events.is_empty());
    })
    .await
    .unwrap();
    assert_eq!(client.generation(), 0);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn repeated_close_or_last_owner_drop_reaps_unfinished_handshakes() {
    use std::{io::ErrorKind, sync::Arc, time::Duration};
    use tokio::{io::AsyncReadExt, net::TcpListener, time::timeout};

    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    timeout(Duration::from_secs(30), async {
        for cycle in 0..32 {
            let endpoint = Endpoint::new("127.0.0.1".into(), port, KEY, true, None).unwrap();
            let client = Arc::new(Client::start(endpoint, 1).unwrap());
            let observer = Arc::downgrade(&client);
            let (mut peer, _) = listener.accept().await.unwrap();
            // This loopback peer never authenticates or returns application data.
            peer.read_exact(&mut [0u8]).await.unwrap();
            assert_eq!(client.next_batch().await.len(), 1);
            if cycle % 2 == 0 {
                let mut tasks = tokio::task::JoinSet::new();
                for _ in 0..4 {
                    let active = Arc::clone(&client);
                    tasks.spawn(async move { assert!(active.next_batch().await.is_empty()) });
                }
                tokio::task::yield_now().await;
                tokio::join!(client.close(), client.close());
                while let Some(completed) = tasks.join_next().await {
                    completed.unwrap();
                }
                assert_eq!(client.generation(), 0);
            }
            drop(client);
            assert!(observer.upgrade().is_none());
            // The peer must observe a real terminal event even when the owner
            // disappears without waiting for close. Discard handshake bytes.
            if let Err(error) = tokio::io::copy(&mut peer, &mut tokio::io::sink()).await {
                assert_eq!(error.kind(), ErrorKind::ConnectionReset);
            }
        }
    })
    .await
    .expect("closing or dropping a client must retire its socket");
}

/// These tests always use a fresh isolated loopback TLS endpoint. Release
/// builds (including --all-features) cannot opt into this fixture trust.
#[cfg(all(feature = "fixture-ca", debug_assertions))]
mod tls {
    use super::*;
    use grchat_core::Event;
    use rustls::{ServerConfig, pki_types::PrivatePkcs8KeyDer};
    use serde_json::Value;
    use std::{collections::VecDeque, sync::Arc, time::Duration};
    use tokio::{
        io::{AsyncBufReadExt, AsyncWriteExt, BufStream},
        net::{TcpListener, TcpStream},
        time::{advance, pause, resume, timeout},
    };
    use tokio_rustls::{TlsAcceptor, server::TlsStream};

    type Peer = BufStream<TlsStream<TcpStream>>;

    struct Fixture {
        listener: TcpListener,
        acceptor: TlsAcceptor,
        client: Arc<Client>,
        backlog: VecDeque<Event>,
    }

    fn ping(id: &str) -> Request {
        Request::new("ping".into(), Some(id.into()), "{}".into()).unwrap()
    }

    async fn read(peer: &mut Peer) -> Value {
        let mut line = String::new();
        timeout(Duration::from_secs(3), peer.read_line(&mut line))
            .await
            .unwrap()
            .unwrap();
        serde_json::from_str(&line).unwrap()
    }

    async fn write(peer: &mut Peer, line: &str) {
        peer.write_all(line.as_bytes()).await.unwrap();
        peer.write_all(b"\n").await.unwrap();
        peer.flush().await.unwrap();
    }

    impl Fixture {
        async fn new(max_queued: usize, trust: bool, subject: &str) -> Self {
            let rcgen::CertifiedKey { cert, signing_key } =
                rcgen::generate_simple_self_signed(vec![subject.into()]).unwrap();
            let config = ServerConfig::builder_with_provider(Arc::new(
                rustls::crypto::aws_lc_rs::default_provider(),
            ))
            .with_safe_default_protocol_versions()
            .unwrap()
            .with_no_client_auth()
            .with_single_cert(
                vec![cert.der().clone()],
                PrivatePkcs8KeyDer::from(signing_key.serialize_der()).into(),
            )
            .unwrap();
            let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
            let port = listener.local_addr().unwrap().port();
            let pem = cert.pem();
            let endpoint = Endpoint::new(
                "127.0.0.1".into(),
                port,
                KEY,
                false,
                trust.then_some(pem.as_bytes()),
            )
            .unwrap();
            let client = Arc::new(Client::start(endpoint, max_queued).unwrap());
            Self {
                listener,
                acceptor: Arc::new(config).into(),
                client,
                backlog: VecDeque::new(),
            }
        }

        async fn event(&mut self) -> Event {
            if self.backlog.is_empty() {
                self.backlog.extend(
                    timeout(Duration::from_secs(4), self.client.next_batch())
                        .await
                        .expect("event deadline"),
                );
            }
            self.backlog.pop_front().expect("client stopped")
        }

        async fn accept(&mut self, generation: u32) -> Peer {
            assert!(matches!(self.event().await, Event::Connecting));
            let (socket, _) = timeout(Duration::from_secs(4), self.listener.accept())
                .await
                .unwrap()
                .unwrap();
            let peer = timeout(Duration::from_secs(4), self.acceptor.accept(socket))
                .await
                .unwrap()
                .unwrap();
            assert!(matches!(self.event().await,
                Event::Connected { generation: g } if g == generation));
            assert_eq!(self.client.generation(), generation);
            BufStream::new(peer)
        }
    }

    #[tokio::test]
    async fn rejects_untrusted_peer_and_wrong_identity() {
        for (trust, subject) in [(false, "127.0.0.1"), (true, "elsewhere.invalid")] {
            let mut f = Fixture::new(8, trust, subject).await;
            assert!(matches!(f.event().await, Event::Connecting));
            let (socket, _) = f.listener.accept().await.unwrap();
            let result = timeout(Duration::from_secs(5), f.acceptor.accept(socket))
                .await
                .unwrap();
            assert!(result.is_err());
            assert!(matches!(
                f.event().await,
                Event::Disconnected {
                    generation: 0,
                    reason: Fault::Tls
                }
            ));
            assert_eq!(f.client.generation(), 0);
            f.client.close().await;
        }
    }

    #[tokio::test]
    async fn checked_replies_retain_wire_order_and_reject_only_the_wrong_ticket() {
        use grchat_core::sync::{SyncRequest, Target};
        use serde_json::json;
        let mut fixture = Fixture::new(32, true, "127.0.0.1").await;
        let mut peer = fixture.accept(1).await;
        let history =
            || SyncRequest::history("fixture".into(), Target::Dialog("d".into()), 2, None).unwrap();
        let a = fixture.client.submit_sync(1, history()).unwrap();
        let b = fixture.client.submit_sync(1, history()).unwrap();
        let first = read(&mut peer).await;
        let second = read(&mut peer).await;
        assert_eq!(first["type"], "history");
        assert_eq!(first["dm_id"], "d");
        let wrong = json!({"type":"history","req_id":second["req_id"],"messages":[{"message_id":"1","dm_id":"other"}]});
        let correct = json!({"type":"history","req_id":first["req_id"],"messages":[{"message_id":"2","dm_id":"d","future_extension":42}]});
        write(&mut peer, &wrong.to_string()).await;
        write(&mut peer, r#"{"type":"ice","seq":2}"#).await;
        let correct = correct.to_string();
        write(&mut peer, &correct).await;
        assert!(
            matches!(fixture.event().await, Event::Rejected {generation:1,ticket,reason:Fault::Invalid} if ticket == b)
        );
        assert!(matches!(
            fixture.event().await,
            Event::Envelope {
                generation: 1,
                ticket: None,
                ..
            }
        ));
        assert!(
            matches!(fixture.event().await, Event::Envelope {generation:1,ticket:Some(ticket),line} if ticket == a && line == correct)
        );
        fixture.client.close().await;
    }

    #[tokio::test]
    async fn preserves_wire_order_and_correlates_out_of_order_replies() {
        let mut f = Fixture::new(32, true, "127.0.0.1").await;
        let mut peer = f.accept(1).await;
        let a = f.client.submit(1, ping("a")).unwrap();
        let b = f.client.submit(1, ping("b")).unwrap();
        for id in ["a", "b"] {
            let request = read(&mut peer).await;
            assert_eq!(request["v"], 1);
            assert_eq!(request["req_id"], id);
        }
        write(
            &mut peer,
            r#"{"type":"call_offer","seq":1}
{"type":"fake","sig":"malformed"}
{"type":"pong","req_id":"b"}
{"type":"login_ok","req_id":"unknown"}
{"type":"ice","seq":2}
{"type":"pong","req_id":"a"}"#,
        )
        .await;
        for (expected, verb) in [
            (None, "call_offer"),
            (Some(b), "pong"),
            (None, "ice"),
            (Some(a), "pong"),
        ] {
            let Event::Envelope {
                generation,
                ticket,
                line,
            } = f.event().await
            else {
                panic!()
            };
            assert_eq!(generation, 1);
            assert_eq!(ticket, expected);
            assert_eq!(serde_json::from_str::<Value>(&line).unwrap()["type"], verb);
        }
        let next = f.client.submit(1, ping("a")).unwrap();
        assert_ne!(next, a);
        assert_eq!(read(&mut peer).await["req_id"], "a");
        f.client.close().await;
    }

    #[tokio::test]
    async fn duplicate_cancel_timeout_and_late_result() {
        let mut f = Fixture::new(16, true, "127.0.0.1").await;
        let mut peer = f.accept(1).await;
        let first = f.client.submit(1, ping("test")).unwrap();
        assert_eq!(read(&mut peer).await["req_id"], "test");
        let duplicate = f.client.submit(1, ping("test")).unwrap();
        assert!(matches!(f.event().await, Event::Rejected {
            ticket, reason: Fault::Duplicate, .. } if ticket == duplicate));
        f.client.cancel(1, first).unwrap();
        assert!(matches!(f.event().await, Event::Rejected {
            ticket, reason: Fault::Cancelled, .. } if ticket == first));
        let blocked = f.client.submit(1, ping("test")).unwrap();
        assert!(matches!(f.event().await, Event::Rejected {
            ticket, reason: Fault::Ambiguous, .. } if ticket == blocked));
        write(
            &mut peer,
            r#"{"type":"pong","req_id":"test"}
{"type":"marker"}"#,
        )
        .await;
        assert!(
            matches!(f.event().await, Event::Envelope { ticket: None, line, .. } if line.contains("marker"))
        );
        let timed = f.client.submit(1, ping("test")).unwrap();
        assert_eq!(read(&mut peer).await["req_id"], "test");
        pause();
        advance(Duration::from_secs(16)).await;
        resume();
        assert!(matches!(f.event().await, Event::Rejected {
            ticket, reason: Fault::TimedOut, .. } if ticket == timed));
        f.client.close().await;
    }

    #[tokio::test]
    async fn disconnect_does_not_replay_a_write_and_old_generation_cannot_submit() {
        let mut f = Fixture::new(32, true, "127.0.0.1").await;
        let mut old = f.accept(1).await;
        f.client
            .submit(
                1,
                Request::new("message_send".into(), Some("old".into()), "{}".into()).unwrap(),
            )
            .unwrap();
        assert_eq!(read(&mut old).await["type"], "message_send");
        drop(old);
        assert!(matches!(
            f.event().await,
            Event::Disconnected { generation: 1, .. }
        ));
        assert_eq!(f.client.submit(1, ping("old")), Err(Fault::Offline));
        let mut current = f.accept(2).await;
        assert_eq!(f.client.submit(1, ping("old")), Err(Fault::Offline));
        let ticket = f.client.submit(2, ping("old")).unwrap();
        assert_eq!(read(&mut current).await["type"], "ping");
        write(&mut current, r#"{"type":"pong","req_id":"old"}"#).await;
        assert!(matches!(f.event().await, Event::Envelope {
            generation: 2, ticket: Some(t), .. } if t == ticket));
        assert!(
            timeout(Duration::from_millis(80), f.listener.accept())
                .await
                .is_err()
        );
        f.client.close().await;
    }

    #[tokio::test]
    async fn queue_overflow_is_observable_and_recovers() {
        let mut f = Fixture::new(2, true, "127.0.0.1").await;
        let mut peer = f.accept(1).await;
        write(
            &mut peer,
            r#"{"type":"call_offer"}
{"type":"ice"}
{"type":"ice"}
{"type":"call_answer"}"#,
        )
        .await;
        timeout(Duration::from_secs(3), async {
            while f.client.generation() != 0 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(matches!(
            f.event().await,
            Event::Disconnected {
                generation: 1,
                reason: Fault::Overflow,
            }
        ));
        let mut peer = f.accept(2).await;
        write(&mut peer, r#"{"type":"new"}"#).await;
        assert!(matches!(
            f.event().await,
            Event::Envelope { generation: 2, .. }
        ));
        f.client.close().await;
    }

    #[tokio::test]
    async fn keepalive_and_silent_peer_timeout() {
        let mut f = Fixture::new(16, true, "127.0.0.1").await;
        let mut peer = f.accept(1).await;
        pause();
        advance(Duration::from_secs(46)).await;
        resume();
        let beat = read(&mut peer).await;
        assert_eq!(beat["type"], "ping");
        assert!(beat["req_id"].as_str().unwrap().starts_with("__ka"));
        pause();
        advance(Duration::from_secs(16)).await;
        resume();
        assert!(matches!(
            f.event().await,
            Event::Disconnected {
                generation: 1,
                reason: Fault::TimedOut
            }
        ));
        f.client.close().await;
    }
}

//! Windows and host-side tests for moving an owned input buffer to a reply.
//! No application accounts or certificates. Synthetic signing uses the same
//! library as the protocol tests and happens outside the measured interval.
use super::{Fault, Lines, MAX_RESPONSE, RETAINED_BYTES, SignatureGate};
use aws_lc_rs::signature::{Ed25519KeyPair, KeyPair};
use serde_json::json;
use std::{hint::black_box, time::Instant};

#[test]
fn transfer_retains_no_spare_capacity_or_previous_page() {
    for size in [
        1,
        RETAINED_BYTES - 1,
        RETAINED_BYTES,
        RETAINED_BYTES + 1,
        RETAINED_BYTES * 3,
        MAX_RESPONSE,
    ] {
        let data = "x".repeat(size);
        let mut reader = Lines::default();
        for part in data.as_bytes().chunks(8192) {
            reader.feed_received(part, |_| panic!()).unwrap();
        }
        let mut delivered = Vec::new();
        reader
            .feed_received("\r\n\n🦀\nnext".as_bytes(), |line| {
                let text = line.into_text()?;
                assert_eq!(text.capacity(), text.len());
                delivered.push(text);
                Ok(())
            })
            .unwrap();
        assert_eq!(delivered[0], data);
        assert_eq!(delivered[1], "🦀");
        assert!(reader.incomplete());
        assert!(reader.pending.capacity() <= RETAINED_BYTES);
        reader
            .feed_received(b"\n", |line| {
                assert_eq!(line.into_text()?, "next");
                Ok(())
            })
            .unwrap();
        assert!(!reader.incomplete());
    }
}

#[test]
fn transfer_rejects_malformed_utf8_and_callback_errors_stop_delivery() {
    let mut invalid = vec![b'a'; RETAINED_BYTES + 1];
    invalid.extend_from_slice(b"\xff\nok\n");
    let mut count = 0;
    let result = Lines::default().feed_received(&invalid, |line| {
        count += 1;
        line.into_text().map(drop)
    });
    assert_eq!(result, Err(Fault::Invalid));
    assert_eq!(count, 1);
}

fn signed(key: &Ed25519KeyPair, size: usize) -> Vec<u8> {
    let slot = "0".repeat(128);
    let source = format!(
        r#"{{"type":"history","req_id":"synthetic","text":"{}","sig":"{slot}"}}"#,
        "x".repeat(size)
    );
    let signature = hex::encode(key.sign(source.as_bytes()));
    (source.replace(&slot, &signature) + "\n").into_bytes()
}

#[test]
fn signed_large_page_matches_the_wire_with_fragmented_reads() {
    let key = Ed25519KeyPair::generate().unwrap();
    let gate = SignatureGate::new(&hex::encode(key.public_key()), true).unwrap();
    let page = signed(&key, RETAINED_BYTES * 2);
    let mut reader = Lines::default();
    let mut count = 0;
    for chunk in page.chunks(8191) {
        reader
            .feed_received(chunk, |mut line| {
                assert_eq!(gate.verify(line.bytes())?.as_deref(), Some("synthetic"));
                let body = line.into_text()?;
                assert_eq!(body.as_bytes(), &page[..page.len() - 1]);
                count += 1;
                Ok(())
            })
            .unwrap();
    }
    assert_eq!(count, 1);
    assert!(!reader.incomplete());
    assert_eq!(reader.pending.capacity(), 0);
}

#[derive(Default)]
struct Sample {
    reader: Lines,
    full_ns: Vec<u64>,
    move_ns: Vec<u64>,
    reused: u32,
}

impl Sample {
    fn run(&mut self, packet: &[u8], gate: &SignatureGate, control: bool, record: bool) {
        let start = Instant::now();
        for chunk in packet.chunks(8192) {
            self.reader
                .feed_received(chunk, |mut line| {
                    black_box(gate.verify(line.bytes())?);
                    let before = line.bytes().as_ptr();
                    let move_start = Instant::now();
                    let body = if control {
                        String::from_utf8(line.bytes().to_vec()).map_err(|_| Fault::Invalid)?
                    } else {
                        line.into_text()?
                    };
                    let elapsed = move_start.elapsed().as_nanos() as u64;
                    assert_eq!(body.len(), packet.len() - 1);
                    assert_eq!(body.len(), body.capacity());
                    if record {
                        self.move_ns.push(elapsed);
                        self.reused += u32::from(before == body.as_ptr());
                    }
                    black_box(body);
                    Ok(())
                })
                .unwrap();
        }
        if record {
            self.full_ns.push(start.elapsed().as_nanos() as u64);
        }
    }

    fn emit(&mut self, name: &str, size: usize) {
        fn stats(values: &mut [u64]) -> serde_json::Value {
            values.sort_unstable();
            let at = |q: usize| values[(values.len() * q).div_ceil(100) - 1];
            json!({"n":values.len(),"p50":at(50),"p95":at(95),"p99":at(99),"max":values.last()})
        }
        let sample = json!({
            "case":"rust-page",
            "method":name,
            "wire_bytes":size,
            "retained_pointer": self.reused,
            "delivery_ns": stats(&mut self.move_ns),
            "signed_receive_ns": stats(&mut self.full_ns),
        });
        println!("{sample}");
    }
}

#[test]
#[ignore = "explicit synthetic timing probe, run with --profile lab"]
fn measure_handoff() {
    let key = Ed25519KeyPair::generate().unwrap();
    let gate = SignatureGate::new(&hex::encode(key.public_key()), true).unwrap();
    for size in [96, 131_072, 262_144, 1_048_576, 4_194_304] {
        let page = signed(&key, size);
        let mut baseline = Sample::default();
        let mut current = Sample::default();
        for i in 0..108 {
            if i % 2 == 0 {
                baseline.run(&page, &gate, true, i >= 8);
                current.run(&page, &gate, false, i >= 8);
            } else {
                current.run(&page, &gate, false, i >= 8);
                baseline.run(&page, &gate, true, i >= 8);
            }
        }
        baseline.emit("copy", page.len());
        current.emit("handoff", page.len());
    }
}

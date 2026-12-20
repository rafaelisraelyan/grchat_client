use std::{hint::black_box, time::Duration};

use aws_lc_rs::signature::{Ed25519KeyPair, KeyPair};
use criterion::{BenchmarkId, Criterion, Throughput, criterion_group, criterion_main};
use grchat_core::protocol::{Lines, SignatureGate};

fn protocol(c: &mut Criterion) {
    // All keys and payloads are synthetic. Signing and fixture preparation
    // are intentionally excluded from the receiving-side benchmark.
    let key = Ed25519KeyPair::generate().unwrap();
    let gate = SignatureGate::new(&hex::encode(key.public_key()), true).unwrap();
    let mut group = c.benchmark_group("signed_jsonl");
    group.sample_size(40);
    group.warm_up_time(Duration::from_secs(1));
    group.measurement_time(Duration::from_secs(3));
    for (name, field, n) in [
        ("push", "text", 96),
        ("file_window", "data", 131_072),
        ("page", "text", 1_048_576),
    ] {
        let slot = "0".repeat(128);
        let payload = "a".repeat(n);
        let unsigned = format!(r#"{{"type":"message_new","{field}":"{payload}","sig":"{slot}"}}"#);
        let signed = unsigned.replace(&slot, &hex::encode(key.sign(unsigned.as_bytes()))) + "\n";
        group.throughput(Throughput::Bytes(signed.len() as u64));
        group.bench_with_input(BenchmarkId::from_parameter(name), &signed, |b, input| {
            let mut reader = Lines::default();
            b.iter(|| {
                for block in black_box(input.as_bytes()).chunks(8192) {
                    reader
                        .feed(block, |line| {
                            black_box(gate.verify(line)?);
                            Ok(())
                        })
                        .unwrap();
                }
            });
        });
    }
    group.finish();
}

criterion_group!(benches, protocol);
criterion_main!(benches);

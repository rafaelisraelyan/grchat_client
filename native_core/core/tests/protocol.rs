use aws_lc_rs::signature::{Ed25519KeyPair, KeyPair};
use grchat_core::{
    Fault,
    protocol::{Lines, MAX_RESPONSE, SignatureGate, new_request_id},
};
use proptest::prelude::*;
use uuid::Uuid;

fn gate(signer: &Ed25519KeyPair, strict: bool) -> SignatureGate {
    SignatureGate::new(&hex::encode(signer.public_key()), strict).unwrap()
}

fn signed(key: &Ed25519KeyPair, before_sig: &str) -> Vec<u8> {
    let line = format!(r#"{{{before_sig},"sig":"{}"}}"#, "0".repeat(128));
    let signature = hex::encode(key.sign(line.as_bytes()));
    line.replace(&"0".repeat(128), &signature).into_bytes()
}

#[test]
fn java_splice_preserves_signed_utf8_bytes() {
    let key = Ed25519KeyPair::generate().unwrap();
    let verify = gate(&key, true);
    let mut line = signed(
        &key,
        r#""type":"message","req_id":"r7","nested":{"sig":"data"},"text":"Привет \"sig\": 🦀","ts":123"#,
    );
    let wire = line.clone();
    assert_eq!(verify.verify(&mut line), Ok(Some("r7".into())));
    assert_eq!(wire, line);
    assert_eq!(
        gate(&Ed25519KeyPair::generate().unwrap(), false).verify(&mut line),
        Err(Fault::Signature)
    );
    assert_eq!(wire, line);
    let pos = line.iter().position(|&b| b == b'7').unwrap();
    line[pos] = b'8';
    let changed = line.clone();
    assert_eq!(verify.verify(&mut line), Err(Fault::Signature));
    assert_eq!(line, changed);
}

#[test]
fn optional_signing_does_not_accept_a_malformed_slot() {
    let key = Ed25519KeyPair::generate().unwrap();
    let loose = gate(&key, false);
    let strict = gate(&key, true);
    let mut push = br#"{"type":"message","record":{"sig":"nested"}}"#.to_vec();
    assert_eq!(loose.verify(&mut push), Ok(None));
    assert_eq!(strict.verify(&mut push), Err(Fault::Signature));
    for malformed in [
        r#"{"type":"pong","sig":null}"#,
        r#"{"type":"pong","sig":""}"#,
        r#"{"type":"pong","sig":{}}"#,
        r#"{"type":"pong","sig": "bad"}"#,
        r#"{"type":"pong","s\u0069g":"bad"}"#,
        r#"{"type":"pong","sig":"bad","sig":"second"}"#,
        r#"{"type":"pong","req_id":"x","req_id":"y"}"#,
        r#"{"type":"pong","req_id":null}"#,
        r#"{"type":"pong","req_id":false}"#,
        r#"{"type":"pong","type":"message"}"#,
        r#"{"type":"pong"}{}"#,
        r#"[]"#,
        r#"["pong","a"]"#,
        r#" ["push"]"#,
    ] {
        assert!(loose.verify(&mut malformed.as_bytes().to_vec()).is_err());
    }
    assert!(loose.verify(&mut [0xff, 0x80]).is_err());
}

#[test]
fn every_boundary_is_valid_even_inside_unicode_and_crlf() {
    let input = "первая\r\n\n🦀\nтретья\r\nнеполная".as_bytes();
    for split in 0..=input.len() {
        let mut lines = Lines::default();
        let mut out = Vec::new();
        for part in [&input[..split], &input[split..]] {
            lines
                .feed(part, |line| {
                    out.push(String::from_utf8(line.to_vec()).unwrap());
                    Ok(())
                })
                .unwrap();
        }
        assert_eq!(out, ["первая", "🦀", "третья"]);
        assert!(lines.incomplete());
    }
}

#[test]
fn max_bytes_excludes_only_the_trailing_cr() {
    let mut lines = Lines::default();
    let full = vec![b'x'; MAX_RESPONSE];
    lines.feed(&full, |_| panic!()).unwrap();
    lines.feed(b"\r", |_| panic!()).unwrap();
    lines
        .feed(b"\n", |line| {
            assert_eq!(line.len(), MAX_RESPONSE);
            Ok(())
        })
        .unwrap();
    assert!(!lines.incomplete());
    lines.feed(&full, |_| panic!()).unwrap();
    assert_eq!(lines.feed(b"x", |_| panic!()), Err(Fault::Oversized));
}

#[test]
fn operation_id_contract() {
    let mut seen = std::collections::HashSet::new();
    for _ in 0..2048 {
        let id = new_request_id();
        let parsed = Uuid::parse_str(&id).unwrap();
        assert_eq!(parsed.get_version_num(), 4);
        assert_eq!(parsed.get_variant(), uuid::Variant::RFC4122);
        assert_eq!(parsed.to_string(), id);
        assert!(seen.insert(parsed));
    }
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 4000, failure_persistence: None, ..ProptestConfig::default() })]
    #[test]
    fn fuzz_bytes_and_fragmentation(input in proptest::collection::vec(any::<u8>(), 0..1024), size in 1usize..80) {
        let gate = SignatureGate::new(&"0".repeat(64), true).unwrap();
        let expected = input.split_inclusive(|&byte| byte == b'\n')
            .filter_map(|s| s.strip_suffix(b"\n"))
            .map(|s| s.strip_suffix(b"\r").unwrap_or(s))
            .filter(|s| !s.is_empty()).map(<[u8]>::to_vec).collect::<Vec<_>>();
        let mut out = Vec::new();
        let mut lines = Lines::default();
        for chunk in input.chunks(size) {
            lines.feed(chunk, |line| {
                let wire = line.to_vec();
                let _ = gate.verify(line);
                assert_eq!(line, wire);
                out.push(wire);
                Ok(())
            }).unwrap();
        }
        prop_assert_eq!(expected, out);
    }
}

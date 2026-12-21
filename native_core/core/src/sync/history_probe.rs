//! Offline checks for the validation step after signature verification.
//! No socket, signer, database, FFI object or stored account is used.
use super::*;
use crate::sync::{Dialog, Expected, Listing, SyncRequest};
use serde_json::json;
use serde_json::value::RawValue;
use std::{collections::HashSet, hint::black_box, time::Instant};

const DM: &str = "00000000-0000-4000-8000-000000000001";

fn expected(limit: u32) -> Expected {
    Expected::History {
        target: Target::Dialog(DM.into()),
        limit,
        before: Some("cursor".into()),
    }
}

// Snapshot of the former history-specific path. Other response types never
// run through this comparison. The input and the check are identical in both
// modes and no measuring code is included in application binaries.
#[derive(Deserialize)]
struct Legacy<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
    code: Option<&'a str>,
    #[serde(borrow, rename = "communities")]
    _communities: Option<&'a RawValue>,
    #[serde(borrow, rename = "dms")]
    _dms: Option<Vec<Dialog<'a>>>,
    #[serde(borrow)]
    messages: Option<Vec<Item<'a>>>,
}

fn legacy(expected: &Expected, line: &str) -> Result<(), Fault> {
    let Expected::History {
        target,
        limit,
        before,
    } = expected
    else {
        panic!()
    };
    let response: Legacy<'_> = serde_json::from_str(line).map_err(|_| Fault::Invalid)?;
    if response.kind == "error" {
        return response
            .code
            .filter(|code| !code.is_empty())
            .map(|_| ())
            .ok_or(Fault::Invalid);
    }
    if response.kind != "history" {
        return Err(Fault::Invalid);
    }
    let items = response.messages.ok_or(Fault::Invalid)?;
    if items.len() > *limit as usize {
        return Err(Fault::Invalid);
    }
    let mut ids = HashSet::new();
    for item in items {
        let correct_scope = match target {
            Target::Channel(id) => item.channel_id == Some(id.as_str()) && item.dm_id.is_none(),
            Target::Dialog(id) => item.dm_id == Some(id.as_str()) && item.channel_id.is_none(),
        };
        if !correct_scope
            || !valid_id(item.message_id)
            || Some(item.message_id) == before.as_deref()
            || !ids.insert(item.message_id)
        {
            return Err(Fault::Invalid);
        }
    }
    Ok(())
}

fn line(count: usize, body: usize, late_type: bool) -> String {
    let text = "Ж".repeat(body / 2);
    assert_eq!(text.len(), body);
    let mut data = String::new();
    for i in 0..count {
        if i > 0 {
            data.push(',');
        }
        let row = if body == 0 {
            json!({"dm_id":DM,"message_id":i.to_string()})
        } else {
            // The input order is chronological. IDs are deliberately not
            // ordered, so duplicate checks do not get a sorted benchmark.
            let prefix = (i as u32).wrapping_mul(2_654_435_761);
            json!({
                "dm_id":DM,"message_id":format!("{prefix:08x}-0000-4000-8001-{i:012}"),
                "author_id":"00000000-0000-4000-8002-000000000004",
                "author_nick":"synthetic","kind":"text","attachments":[],
                "created_at":"2026-12-01T10:00:00Z","text":text,"annotations":{"future":true}
            })
        };
        data.push_str(&row.to_string());
    }
    if late_type {
        format!(r#"{{"v":1,"messages":[{data}],"type":"history","req_id":"fixture"}}"#)
    } else {
        format!(r#"{{"v":1,"type":"history","req_id":"fixture","messages":[{data}]}}"#)
    }
}

#[test]
fn all_limits_match_the_existing_contract_in_both_field_orders() {
    for limit in 1..=100 {
        let command = expected(limit);
        for count in [0, limit - 1, limit, limit + 1] {
            for late_type in [true, false] {
                let packet = line(count as usize, 0, late_type);
                let result = command.validate(&packet);
                assert_eq!(result, legacy(&command, &packet));
                assert_eq!(result.is_ok(), count <= limit);
            }
        }
    }
}

#[test]
fn extension_names_do_not_change_unrelated_response_types() {
    let cmd = expected(2);
    for accepted in [
        r#"{"type":"history","messages":[],"dms":[42],"communities":false,"future":{"messages":[false]}}"#,
        r#"{"messages":[],"type":"history","future":[{}]}"#,
        r#"{"type":"error","code":"RATE_LIMITED","rate_scope":"connection","retry_after_ms":3,"messages":{}}"#,
        r#"{"messages":{},"type":"error","code":"FRAME_TOO_LARGE"}"#,
    ] {
        assert_eq!(cmd.validate(accepted), Ok(()));
    }
    for bad in [
        r#"{"type":"history","messages":null}"#,
        r#"{"type":"history","messages":{}}"#,
        r#"{"type":"history","messages":[["id",null,"00000000-0000-4000-8000-000000000001"]]}"#,
        r#"{"messages":null,"type":"history"}"#,
        r#"{"type":"history","messages":[],"messages":[]}"#,
        r#"{"messages":[],"type":"history","type":"error","code":"err"}"#,
        r#"{"type":"history","messages":[]} []"#,
        r#"{"type":"history"}"#,
        r#"{"type":"error","code":""}"#,
        r#"{"type":"error","code":"a","code":"b"}"#,
        r#"{"type":"error","messages":[]}"#,
        r#"{"messages":{},"type":"error","code":""}"#,
        r#"{"messages":{},"messages":[],"type":"error","code":"a"}"#,
        r#"{"messages":{},"type":"error","type":"history","code":"a"}"#,
        r#"{"messages":{},"type":"error","code":"a","code":"b"}"#,
    ] {
        assert_eq!(cmd.validate(bad), Err(Fault::Invalid));
    }
    let dm = SyncRequest::listing("fixture".into(), Listing::Dialogs).unwrap();
    assert!(
        dm.expected
            .validate(r#"{"type":"dm_list","dms":[],"messages":true}"#)
            .is_ok()
    );
    let reads = SyncRequest::reads("fixture".into(), vec!["d:a".into()], None).unwrap();
    assert!(
        reads
            .expected
            .validate(r#"{"type":"read_state","states":[],"messages":false,"dms":7}"#)
            .is_ok()
    );
    let rooms = SyncRequest::listing("fixture".into(), Listing::Communities).unwrap();
    assert!(
        rooms
            .expected
            .validate(r#"{"type":"my_communities","communities":[],"messages":{},"dms":[]}"#)
            .is_ok()
    );
}

#[test]
fn nonadjacent_ids_and_first_cursor_are_checked_in_both_orders() {
    for late_type in [true, false] {
        let packet = line(100, 0, late_type);
        let command = expected(100);
        assert!(command.validate(&packet).is_ok());
        for replacement in ["0", "cursor", "", "é".repeat(257).as_str()] {
            let bad = packet.replace(
                r#""message_id":"99""#,
                &format!(r#""message_id":"{replacement}""#),
            );
            assert_ne!(bad, packet);
            assert_eq!(command.validate(&bad), Err(Fault::Invalid));
        }
    }
}

#[test]
fn the_visitor_stops_at_the_first_excess_item() {
    struct Spy<'a> {
        rows: &'a [String],
        consumed: usize,
    }
    impl<'de> SeqAccess<'de> for Spy<'de> {
        type Error = serde_json::Error;
        fn next_element_seed<T: DeserializeSeed<'de>>(
            &mut self,
            seed: T,
        ) -> Result<Option<T::Value>, Self::Error> {
            let Some(row) = self.rows.get(self.consumed) else {
                return Ok(None);
            };
            self.consumed += 1;
            seed.deserialize(&mut serde_json::Deserializer::from_str(row))
                .map(Some)
        }
    }
    let rows = (0..128)
        .map(|id| json!({"dm_id":DM,"message_id":id.to_string()}).to_string())
        .collect::<Vec<_>>();
    for limit in [1, 2, 63, 64, 99, 100] {
        let mut seq = Spy {
            rows: &rows,
            consumed: 0,
        };
        let page = History {
            target: &Target::Dialog(DM.into()),
            limit,
            before: None,
        };
        assert!(page.visit_seq(&mut seq).is_err());
        assert_eq!(seq.consumed, limit + 1);
    }
}

#[test]
#[ignore = "isolated A/B probe, use --profile lab"]
fn measure_validation() {
    let mode = std::env::var("GRCHAT_HISTORY_SAMPLE").unwrap_or_else(|_| "bounded".into());
    let group = std::env::var("GRCHAT_HISTORY_GROUP").unwrap_or_else(|_| "all".into());
    assert!(matches!(group.as_str(), "valid" | "excess" | "all"));
    const SAMPLES: usize = 4000;
    let run = match mode.as_str() {
        "legacy" => legacy as fn(&Expected, &str) -> Result<(), Fault>,
        "bounded" => Expected::validate,
        _ => panic!("invalid sample mode"),
    };
    for (count, body, late_type) in [
        (1, 1024, false),
        (1, 3072, false),
        (100, 1024, false),
        (100, 3072, false),
        (100, 3072, true),
        (101, 0, false),
        (1000, 0, false),
        (10000, 0, false),
    ] {
        if (group == "excess" && count <= 100) || (group == "valid" && count > 100) {
            continue;
        }
        let limit = count.min(100) as u32;
        let command = expected(limit);
        let wire = line(count, body, late_type);
        let vector_bytes = if mode == "legacy" {
            serde_json::from_str::<Legacy<'_>>(&wire)
                .unwrap()
                .messages
                .unwrap()
                .capacity()
                * size_of::<Item<'_>>()
        } else {
            0
        };
        let repeat = if count == 1 { 32 } else { 1 };
        let mut times = Vec::with_capacity(SAMPLES);
        let check = || {
            for _ in 0..repeat {
                let result = run(black_box(&command), black_box(&wire));
                assert_eq!(result.is_ok(), count <= limit as usize);
            }
        };
        for _ in 0..32 {
            check();
        }
        for _ in 0..SAMPLES {
            let start = Instant::now();
            check();
            times.push(start.elapsed().as_nanos() as u64 / repeat);
        }
        times.sort_unstable();
        let rank = |percent: usize| times[(percent * times.len()).div_ceil(100) - 1];
        println!(
            "{}",
            json!({
                "case":"history-validation","mode":mode,"count":count,"body":body,
                "late_type":late_type,"wire_bytes":wire.len(),"item_bytes":size_of::<Item<'_>>(),
                "vector_bytes":vector_bytes,"n":times.len(),"batch":repeat,
                "id_array_bytes":if mode=="bounded" {size_of::<[&str;MAX_ITEMS]>()} else {0},
                "time_ns":{"p50":rank(50),"p95":rank(95),"p99":rank(99),"max":rank(100)}
            })
        );
    }
}

//! An unread snapshot belongs to a single authenticated connection. The
//! application owns its ordered set of keys. Only the current range and the
//! requested identities of an admitted page are held here, never a session.

use std::{collections::HashSet, ops::Range};

use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

use super::{Expected, SyncRequest, valid_id};
use crate::{Fault, protocol::MAX_REQUEST};

const PAGE: u32 = 64;

/// An index-only cursor avoids copying the full conversation list across FFI.
pub struct ReadPlan {
    remaining: Range<u32>,
}

impl ReadPlan {
    pub fn new(len: u32) -> Self {
        Self { remaining: 0..len }
    }
}

impl Iterator for ReadPlan {
    type Item = Range<u32>;

    fn next(&mut self) -> Option<Range<u32>> {
        let start = self.remaining.start;
        if start >= self.remaining.end {
            return None;
        }
        let end = start.saturating_add(PAGE).min(self.remaining.end);
        self.remaining.start = end;
        Some(start..end)
    }
}

#[derive(Serialize, Deserialize)]
struct Scope<'a> {
    #[serde(skip_serializing_if = "Option::is_none")]
    dm_id: Option<&'a str>,
    #[serde(skip_serializing_if = "Option::is_none")]
    channel_id: Option<&'a str>,
}

impl<'a> Scope<'a> {
    fn parse(key: &'a str) -> Result<Self, Fault> {
        let (kind, id) = key.split_once(':').ok_or(Fault::Invalid)?;
        if !valid_id(id) || !matches!(kind, "c" | "d") {
            return Err(Fault::Invalid);
        }
        Ok(Self {
            dm_id: (kind == "d").then_some(id),
            channel_id: (kind == "c").then_some(id),
        })
    }

    fn key(&self) -> Result<String, Fault> {
        match (self.dm_id, self.channel_id) {
            (Some(id), None) if valid_id(id) => Ok(format!("d:{id}")),
            (None, Some(id)) if valid_id(id) => Ok(format!("c:{id}")),
            _ => Err(Fault::Invalid),
        }
    }
}

pub(crate) struct ReadPage {
    requested: HashSet<String>,
    marked: bool,
}

impl SyncRequest {
    /// Marking is a separate, non-retryable mutation with just one scope.
    pub fn reads(token: String, keys: Vec<String>, mark: Option<String>) -> Result<Self, Fault> {
        let token = Zeroizing::new(token);
        if token.len() > MAX_REQUEST || keys.is_empty() || keys.len() > PAGE as usize {
            return Err(Fault::Invalid);
        }
        let scopes = keys
            .iter()
            .map(|k| Scope::parse(k))
            .collect::<Result<Vec<_>, _>>()?;
        let expected = Expected::Reads(ReadPage {
            requested: keys.iter().cloned().collect(),
            marked: mark.is_some(),
        });
        if let Some(message_id) = mark {
            if scopes.len() != 1 || !valid_id(&message_id) {
                return Err(Fault::Invalid);
            }
            #[derive(Serialize)]
            struct Mark<'a> {
                session_token: &'a str,
                #[serde(flatten)]
                scope: &'a Scope<'a>,
                message_id: &'a str,
            }
            Self::new(
                "read_mark",
                Mark {
                    session_token: &token,
                    scope: &scopes[0],
                    message_id: &message_id,
                },
                expected,
            )
        } else {
            #[derive(Serialize)]
            struct Get<'a> {
                session_token: &'a str,
                scopes: Vec<Scope<'a>>,
            }
            Self::new(
                "read_state",
                Get {
                    session_token: &token,
                    scopes,
                },
                expected,
            )
        }
    }
}

impl ReadPage {
    pub(super) fn validate(&self, kind: &str, line: &str) -> Result<(), Fault> {
        if kind
            != if self.marked {
                "read_marked"
            } else {
                "read_state"
            }
        {
            return Err(Fault::Invalid);
        }
        #[derive(Deserialize)]
        struct State<'a> {
            dm_id: Option<&'a str>,
            channel_id: Option<&'a str>,
            unread: u32,
            first_unread_id: Option<&'a str>,
        }
        // Never allocate a response-sized Vec before checking the page limit.
        fn bounded<'de, D>(de: D) -> Result<Vec<State<'de>>, D::Error>
        where
            D: serde::Deserializer<'de>,
        {
            struct Rows;
            impl<'de> serde::de::Visitor<'de> for Rows {
                type Value = Vec<State<'de>>;

                fn expecting(&self, out: &mut std::fmt::Formatter) -> std::fmt::Result {
                    out.write_str("at most 64 read states")
                }

                fn visit_seq<A: serde::de::SeqAccess<'de>>(
                    self,
                    mut seq: A,
                ) -> Result<Self::Value, A::Error> {
                    let mut rows = Vec::new();
                    while let Some(row) = seq.next_element()? {
                        if rows.len() == PAGE as usize {
                            return Err(serde::de::Error::custom("read page too large"));
                        }
                        rows.push(row);
                    }
                    Ok(rows)
                }
            }
            de.deserialize_seq(Rows)
        }
        #[derive(Deserialize)]
        struct Page<'a> {
            #[serde(borrow, deserialize_with = "bounded")]
            states: Vec<State<'a>>,
        }
        let page: Page<'_> = serde_json::from_str(line).map_err(|_| Fault::Invalid)?;
        // Java can omit inaccessible scopes. Older adapters may include a
        // sibling alongside a requested scope. The repository filters it out.
        let mut seen = HashSet::new();
        let mut matched = false;
        for row in page.states {
            let key = Scope {
                dm_id: row.dm_id,
                channel_id: row.channel_id,
            }
            .key()?;
            matched |= self.requested.contains(&key);
            if !seen.insert(key)
                || row.unread > 1000
                || row
                    .first_unread_id
                    .is_some_and(|id| row.unread == 0 || !valid_id(id))
            {
                return Err(Fault::Invalid);
            }
        }
        if !matched && (self.marked || !seen.is_empty()) {
            return Err(Fault::Invalid);
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    #[test]
    fn cursor_is_bounded_and_exhaustion_is_stable() {
        for n in [0, 1, 63, 64, 65, 128, 129, 257] {
            let mut cursor = ReadPlan::new(n);
            let ranges = cursor.by_ref().collect::<Vec<_>>();
            assert_eq!(ranges.len(), n.div_ceil(PAGE) as usize);
            assert!(ranges.iter().all(|r| (1..=64).contains(&r.len())));
            assert!(ranges.into_iter().flatten().eq(0..n));
            assert_eq!(cursor.next(), None);
        }
        let mut edge = ReadPlan {
            remaining: u32::MAX - 5..u32::MAX,
        };
        assert_eq!(edge.next(), Some(u32::MAX - 5..u32::MAX));
        assert_eq!(edge.next(), None);
    }

    fn command(keys: &[&str], mark: Option<&str>) -> Result<SyncRequest, Fault> {
        SyncRequest::reads(
            "fixture".into(),
            keys.iter().map(|k| k.to_string()).collect(),
            mark.map(str::to_owned),
        )
    }

    #[test]
    fn reads_are_scoped_and_unavailable_items_may_be_absent() {
        let read = command(&["d:id", "c:id"], None).unwrap();
        assert_eq!(read.request.verb, "read_state");
        assert_eq!(
            serde_json::from_str::<Value>(&read.request.fields).unwrap(),
            json!({"session_token":"fixture","scopes":[{"dm_id":"id"},{"channel_id":"id"}]})
        );
        let check = |data: Value| read.expected.validate(&data.to_string());
        assert!(check(json!({"type":"read_state","states":[]})).is_ok());
        assert!(check(json!({"type":"read_state","states":[{"dm_id":"id","unread":1000,"first_unread_id":"m"}]})).is_ok());
        assert!(check(json!({"type":"error","code":"RATE_LIMITED","rate_scope":"connection","retry_after_ms":3})).is_ok());
        for rows in [
            json!([{"dm_id":"id","unread":0},{"dm_id":"id","unread":1}]),
            json!([{"channel_id":"other","unread":0}]),
            json!([{"channel_id":"id","dm_id":"id","unread":0}]),
            json!([{"dm_id":"id","unread":-1}]),
            json!([{"dm_id":"id","unread":1001}]),
            json!([{"dm_id":"id","unread":0,"first_unread_id":"x"}]),
            json!([{"channel_id":"id","unread":1,"first_unread_id":""}]),
        ] {
            assert_eq!(
                check(json!({"type":"read_state","states":rows})),
                Err(Fault::Invalid)
            );
        }
        for keys in [vec![], vec!["d:"], vec!["x:id"], vec!["d:id"; 65]] {
            assert!(command(&keys, None).is_err());
        }
    }

    #[test]
    fn mark_is_never_an_empty_snapshot_or_a_batch() {
        let mark = command(&["d:id"], Some("m")).unwrap();
        assert_eq!(mark.request.verb, "read_mark");
        assert_eq!(
            serde_json::from_str::<Value>(&mark.request.fields).unwrap(),
            json!({"session_token":"fixture","dm_id":"id","message_id":"m"})
        );
        let check = |v: Value| mark.expected.validate(&v.to_string());
        let row = json!({"dm_id":"id","unread":0});
        assert!(check(json!({"type":"read_marked","states":[row]})).is_ok());
        let other = json!({"channel_id":"hidden","unread":1});
        assert!(check(json!({"type":"read_marked","states":[row,other]})).is_ok());
        assert!(check(json!({"type":"read_marked","states":[other]})).is_err());
        let mut large = vec![row.clone()];
        large.extend((0..64).map(|id| json!({"channel_id":id.to_string(),"unread":1})));
        assert!(check(json!({"type":"read_marked","states":large})).is_err());
        assert!(check(json!({"type":"error","code":"NOT_FOUND"})).is_ok());
        assert_eq!(
            check(json!({"type":"read_marked","states":[]})),
            Err(Fault::Invalid)
        );
        assert_eq!(
            check(json!({"type":"read_state","states":[row]})),
            Err(Fault::Invalid)
        );
        assert!(command(&["d:id", "c:room"], Some("m")).is_err());
        assert!(command(&["d:id"], Some("")).is_err());
    }
}

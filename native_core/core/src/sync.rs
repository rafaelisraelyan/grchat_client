//! Typed requests for the account and conversation repositories. All pass
//! through the normal application ticket queue. The original signed envelope
//! remains intact for callers that need extension fields.

use std::collections::HashSet;

use serde::{Deserialize, Serialize};
use serde_json::value::RawValue;
use zeroize::Zeroizing;

use crate::{Fault, Request, protocol::MAX_REQUEST};

pub enum Target {
    Channel(String),
    Dialog(String),
}

pub enum Listing {
    Communities,
    Dialogs,
}

#[derive(Default)]
pub(crate) enum Expected {
    #[default]
    Any,
    Login,
    Listing(Listing),
    History {
        target: Target,
        limit: u32,
        before: Option<String>,
    },
}

pub struct SyncRequest {
    pub(crate) request: Request,
    pub(crate) expected: Expected,
}

impl SyncRequest {
    fn new(verb: &str, fields: impl Serialize, expected: Expected) -> Result<Self, Fault> {
        let fields = serde_json::to_string(&fields).map_err(|_| Fault::Invalid)?;
        Ok(Self {
            request: Request::new(verb.into(), None, fields)?,
            expected,
        })
    }

    pub fn login(login: String, password: String) -> Result<Self, Fault> {
        let login = Zeroizing::new(login);
        let password = Zeroizing::new(password);
        if login.len().saturating_add(password.len()) > MAX_REQUEST {
            return Err(Fault::Oversized);
        }
        #[derive(Serialize)]
        struct Credentials<'a> {
            login: &'a str,
            password: &'a str,
        }
        Self::new(
            "login",
            Credentials {
                login: &login,
                password: &password,
            },
            Expected::Login,
        )
    }

    pub fn listing(token: String, listing: Listing) -> Result<Self, Fault> {
        let token = Zeroizing::new(token);
        if token.len() > MAX_REQUEST {
            return Err(Fault::Oversized);
        }
        #[derive(Serialize)]
        struct Account<'a> {
            session_token: &'a str,
        }
        let verb = match listing {
            Listing::Communities => "list_my_communities",
            Listing::Dialogs => "dm_list",
        };
        Self::new(
            verb,
            Account {
                session_token: &token,
            },
            Expected::Listing(listing),
        )
    }

    pub fn history(
        token: String,
        target: Target,
        limit: u32,
        before: Option<String>,
    ) -> Result<Self, Fault> {
        let token = Zeroizing::new(token);
        let (channel_id, dm_id) = match &target {
            Target::Channel(id) => (Some(id), None),
            Target::Dialog(id) => (None, Some(id)),
        };
        if token.len() > MAX_REQUEST
            || !(1..=100).contains(&limit)
            || channel_id.or(dm_id).is_none_or(|id| !valid_id(id))
            || before.as_deref().is_some_and(|id| !valid_id(id))
        {
            return Err(Fault::Invalid);
        }
        #[derive(Serialize)]
        struct Page<'a> {
            session_token: &'a str,
            #[serde(skip_serializing_if = "Option::is_none")]
            channel_id: Option<&'a str>,
            #[serde(skip_serializing_if = "Option::is_none")]
            dm_id: Option<&'a str>,
            limit: u32,
            #[serde(skip_serializing_if = "Option::is_none")]
            before_id: Option<&'a str>,
        }
        let page = Page {
            session_token: &token,
            channel_id: channel_id.map(String::as_str),
            dm_id: dm_id.map(String::as_str),
            limit,
            before_id: before.as_deref(),
        };
        let fields = serde_json::to_string(&page).map_err(|_| Fault::Invalid)?;
        Ok(Self {
            request: Request::new("history".into(), None, fields)?,
            expected: Expected::History {
                target,
                limit,
                before,
            },
        })
    }
}

fn valid_id(id: &str) -> bool {
    !id.is_empty() && id.len() <= 512
}

#[derive(Deserialize)]
struct Login<'a> {
    user_id: &'a str,
    nick: String,
    session_token: &'a str,
    account_v: Option<u32>,
    session_id: Option<&'a str>,
}

#[derive(Deserialize)]
struct Member<'a> {
    user_id: &'a str,
    nick: String,
}

#[derive(Deserialize)]
struct Dialog<'a> {
    dm_id: &'a str,
    #[serde(borrow)]
    members: Vec<Member<'a>>,
}

#[derive(Deserialize)]
struct Item<'a> {
    message_id: &'a str,
    channel_id: Option<&'a str>,
    dm_id: Option<&'a str>,
}

#[derive(Deserialize)]
struct Response<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
    code: Option<&'a str>,
    #[serde(borrow)]
    communities: Option<&'a RawValue>,
    #[serde(borrow)]
    dms: Option<Vec<Dialog<'a>>>,
    #[serde(borrow)]
    messages: Option<Vec<Item<'a>>>,
}

impl Expected {
    /// Validate only after verification, on the bounded pull side of the
    /// queue. Slow Dart or a large page must not block the socket reader.
    pub(crate) fn validate(&self, line: &str) -> Result<(), Fault> {
        if matches!(self, Self::Any) {
            return Ok(());
        }
        let response: Response<'_> = serde_json::from_str(line).map_err(|_| Fault::Invalid)?;
        if response.kind == "error" {
            // Preserve every error detail, including rate_scope, so the one
            // scheduler can decide whether a retry is safe.
            return response
                .code
                .filter(|code| !code.is_empty())
                .map(|_| ())
                .ok_or(Fault::Invalid);
        }
        match (self, response.kind) {
            (Self::Login, "login_ok") => {
                let account: Login<'_> = serde_json::from_str(line).map_err(|_| Fault::Invalid)?;
                let known_session = match (account.account_v, account.session_id) {
                    (None, None) => true,
                    (Some(1), Some(id)) => valid_id(id),
                    _ => false,
                };
                if !valid_id(account.user_id)
                    || account.nick.is_empty()
                    || account.session_token.is_empty()
                    || !known_session
                {
                    return Err(Fault::Invalid);
                }
            }
            (Self::Listing(Listing::Communities), "my_communities") => {
                if !response
                    .communities
                    .is_some_and(|items| items.get().starts_with('['))
                {
                    return Err(Fault::Invalid);
                }
            }
            (Self::Listing(Listing::Dialogs), "dm_list") => {
                let mut dialogs = HashSet::new();
                for thread in response.dms.ok_or(Fault::Invalid)? {
                    let mut members = HashSet::new();
                    if !valid_id(thread.dm_id)
                        || !dialogs.insert(thread.dm_id)
                        || thread.members.iter().any(|m| {
                            !valid_id(m.user_id) || m.nick.is_empty() || !members.insert(m.user_id)
                        })
                    {
                        return Err(Fault::Invalid);
                    }
                }
            }
            (
                Self::History {
                    target,
                    limit,
                    before,
                },
                "history",
            ) => {
                let items = response.messages.ok_or(Fault::Invalid)?;
                if items.len() > *limit as usize {
                    return Err(Fault::Invalid);
                }
                let mut ids = HashSet::new();
                for item in items {
                    let correct_scope = match target {
                        Target::Channel(id) => {
                            item.channel_id == Some(id.as_str()) && item.dm_id.is_none()
                        }
                        Target::Dialog(id) => {
                            item.dm_id == Some(id.as_str()) && item.channel_id.is_none()
                        }
                    };
                    if !correct_scope
                        || !valid_id(item.message_id)
                        || Some(item.message_id) == before.as_deref()
                        || !ids.insert(item.message_id)
                    {
                        return Err(Fault::Invalid);
                    }
                }
            }
            _ => return Err(Fault::Invalid),
        }
        Ok(())
    }
}

/// One logical history read. An oversized page is split newest first and
/// retried at most two levels deep. A short page ends the whole traversal.
/// Only identifiers are retained, never message bodies, tokens or passwords.
pub struct HistoryPlan {
    pending: Vec<(u32, u8)>,
    seen: HashSet<String>,
    before: Option<String>,
}

pub struct Page {
    pub limit: u32,
    pub before: Option<String>,
}

impl HistoryPlan {
    pub fn start(limit: u32, before: Option<String>) -> Result<Self, Fault> {
        if !(1..=100).contains(&limit) || before.as_deref().is_some_and(|id| !valid_id(id)) {
            return Err(Fault::Invalid);
        }
        Ok(Self {
            pending: vec![(limit, 0)],
            seen: before.clone().into_iter().collect(),
            before,
        })
    }

    /// None means FRAME_TOO_LARGE. Some(empty) means end of history.
    pub fn advance(&mut self, ids: Option<Vec<String>>) -> Result<Option<Page>, Fault> {
        let (limit, depth) = self.pending.pop().ok_or(Fault::Invalid)?;
        match ids {
            None if limit > 1 && depth < 2 => {
                let newer = limit / 2;
                self.pending.push((limit - newer, depth + 1));
                self.pending.push((newer, depth + 1));
            }
            None => {
                self.pending.clear();
                return Err(Fault::Oversized);
            }
            Some(ids) => {
                let count = ids.len();
                let oldest = ids.first().cloned();
                if count > limit as usize
                    || ids
                        .into_iter()
                        .any(|id| !valid_id(&id) || !self.seen.insert(id))
                {
                    self.pending.clear();
                    return Err(Fault::Invalid);
                }
                if count < limit as usize {
                    self.pending.clear();
                }
                self.before = oldest;
            }
        };
        Ok(self.pending.last().map(|(limit, _)| Page {
            limit: *limit,
            before: self.before.clone(),
        }))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{Value, json};

    fn fields(command: &SyncRequest) -> Value {
        serde_json::from_str(&command.request.fields).unwrap()
    }

    #[test]
    fn login_does_not_downgrade_a_revocable_session_to_legacy() {
        let command = SyncRequest::login("u".into(), "fixture".into()).unwrap();
        assert_eq!(command.request.verb, "login");
        assert_eq!(fields(&command), json!({"login":"u","password":"fixture"}));
        assert!(SyncRequest::login("u".into(), "x".repeat(MAX_REQUEST)).is_err());
        let mut reply =
            json!({"type":"login_ok","user_id":"id","nick":"u","session_token":"fixture"});
        let check = |value: &Value| command.expected.validate(&value.to_string());
        assert_eq!(check(&reply), Ok(()));
        reply["account_v"] = json!(1);
        assert_eq!(check(&reply), Err(Fault::Invalid));
        reply["session_id"] = json!("s");
        assert_eq!(check(&reply), Ok(()));
        reply["account_v"] = json!(2);
        assert_eq!(check(&reply), Err(Fault::Invalid));
        reply["account_v"] = json!(1);
        reply["session_token"] = json!("");
        assert_eq!(check(&reply), Err(Fault::Invalid));
    }

    #[test]
    fn listings_validate_identity_and_keep_server_errors() {
        let account = SyncRequest::listing("fixture".into(), Listing::Communities).unwrap();
        assert_eq!(account.request.verb, "list_my_communities");
        assert_eq!(fields(&account), json!({"session_token":"fixture"}));
        let check = |line: &str| account.expected.validate(line);
        assert!(check(r#"{"type":"my_communities","communities":[]}"#).is_ok());
        assert!(check(r#"{"type":"my_communities","communities":{}}"#).is_err());
        assert!(check(r#"{"type":"error","code":"NOT_AUTHENTICATED"}"#).is_ok());
        assert!(check(r#"{"type":"error","code":"RATE_LIMITED","rate_scope":"connection","retry_after_ms":200}"#).is_ok());
        assert!(check(r#"{"type":"pong"}"#).is_err());

        let dialogs = SyncRequest::listing("fixture".into(), Listing::Dialogs).unwrap();
        let check = |value: &Value| dialogs.expected.validate(&value.to_string());
        let member = json!({"user_id":"u","nick":"Иван","avatar":"a"});
        let thread = json!({"dm_id":"d","members":[member],"last_message":{"text":"x"}});
        assert!(check(&json!({"type":"dm_list","dms":[thread]})).is_ok());
        assert!(check(&json!({"type":"dm_list","dms":[thread,thread]})).is_err());
        assert!(
            check(&json!({"type":"dm_list","dms":[{"dm_id":"d","members":[member,member]}]}))
                .is_err()
        );
    }

    #[test]
    fn a_page_cannot_switch_scope_repeat_an_id_or_exceed_the_limit() {
        let command = SyncRequest::history(
            "fixture".into(),
            Target::Dialog("d".into()),
            2,
            Some("c".into()),
        )
        .unwrap();
        assert_eq!(
            fields(&command),
            json!({"session_token":"fixture","dm_id":"d","before_id":"c","limit":2})
        );
        let a = json!({"dm_id":"d","message_id":"a","text":"edited","annotations":{"x":1}});
        let b = json!({"dm_id":"d","message_id":"b","deleted":true});
        let c = json!({"dm_id":"d","message_id":"c"});
        let check = |items: Value| {
            command
                .expected
                .validate(&json!({"type":"history","messages":items}).to_string())
        };
        assert!(check(json!([a, b])).is_ok());
        assert!(check(json!([])).is_ok());
        for invalid in [
            json!([a, a]),
            json!([c]),
            json!([a,b,{"dm_id":"d","message_id":"e"}]),
            json!([{"channel_id":"d","message_id":"a"}]),
            json!([{"channel_id":"d","dm_id":"d","message_id":"a"}]),
            json!([{"dm_id":"other","message_id":"a"}]),
        ] {
            assert_eq!(check(invalid), Err(Fault::Invalid));
        }
        let channel =
            SyncRequest::history("fixture".into(), Target::Channel("ch".into()), 1, None).unwrap();
        assert_eq!(
            fields(&channel),
            json!({"session_token":"fixture","channel_id":"ch","limit":1})
        );
        assert!(
            channel
                .expected
                .validate(r#"{"type":"history","messages":[{"channel_id":"ch","message_id":"m"}]}"#)
                .is_ok()
        );
    }

    #[test]
    fn history_plan_reconstructs_odd_pages_and_stops_at_a_short_leaf() {
        let mut plan = HistoryPlan::start(9, Some("10".into())).unwrap();
        let mut step = |ids: Option<&[&str]>| {
            plan.advance(ids.map(|ids| ids.iter().map(|id| (*id).into()).collect()))
                .unwrap()
                .map(|page| (page.limit, page.before.unwrap()))
        };
        assert_eq!(step(None), Some((4, "10".into())));
        assert_eq!(step(None), Some((2, "10".into())));
        assert_eq!(step(Some(&["8", "9"])), Some((2, "8".into())));
        assert_eq!(step(Some(&["6", "7"])), Some((5, "6".into())));
        assert_eq!(step(None), Some((2, "6".into())));
        assert_eq!(step(Some(&["4", "5"])), Some((3, "4".into())));
        assert_eq!(step(Some(&["1", "2", "3"])), None);
        let mut short = HistoryPlan::start(80, None).unwrap();
        short.advance(None).unwrap();
        short.advance(None).unwrap();
        assert!(
            short
                .advance(Some(vec!["oldest".into()]))
                .unwrap()
                .is_none()
        );
        assert!(short.advance(None).is_err());
    }

    #[test]
    fn split_history_matches_unfragmented_reads_for_all_supported_page_sizes() {
        for requested in 1..=100 {
            for available in 0..=requested {
                let mut plan = HistoryPlan::start(requested, None).unwrap();
                let mut page = Page {
                    limit: requested,
                    before: None,
                };
                let mut received = Vec::new();
                let mut attempts = 0;
                loop {
                    attempts += 1;
                    assert!(attempts <= 7);
                    let (_, depth) = *plan.pending.last().unwrap();
                    let ids = if page.limit > 1 && depth < 2 {
                        None
                    } else {
                        let end = page
                            .before
                            .as_ref()
                            .map(|value| value.parse::<u32>().unwrap())
                            .unwrap_or(available);
                        let start = end.saturating_sub(page.limit);
                        received.extend((start..end).rev());
                        Some((start..end).map(|id| id.to_string()).collect())
                    };
                    let Some(next) = plan.advance(ids).unwrap() else {
                        break;
                    };
                    page = next;
                }
                assert!(received.into_iter().eq((0..available).rev()));
            }
        }
    }

    #[test]
    fn history_plan_rejects_overlaps_and_caps_recursion() {
        let mut plan = HistoryPlan::start(4, None).unwrap();
        plan.advance(None).unwrap();
        plan.advance(Some(vec!["a".into(), "b".into()])).unwrap();
        assert!(matches!(
            plan.advance(Some(vec!["b".into()])),
            Err(Fault::Invalid)
        ));
        let mut plan = HistoryPlan::start(100, None).unwrap();
        plan.advance(None).unwrap();
        plan.advance(None).unwrap();
        assert!(matches!(plan.advance(None), Err(Fault::Oversized)));
        assert!(matches!(plan.advance(None), Err(Fault::Invalid)));
    }
}

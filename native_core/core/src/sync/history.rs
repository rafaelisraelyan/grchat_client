//! Validate a signed history reply in place. The socket actor already verified
//! the original bytes. Only IDs borrowed from this page need to be retained.
use std::fmt;

use serde::{
    Deserialize, Deserializer,
    de::{DeserializeSeed, Error, IgnoredAny, MapAccess, SeqAccess, Visitor},
};

use super::{MAX_HISTORY, Target, valid_id};
use crate::Fault;

const MAX_ITEMS: usize = MAX_HISTORY as usize;

#[cfg(test)]
#[path = "history_probe.rs"]
mod probe;

#[derive(Deserialize)]
struct Item<'a> {
    message_id: &'a str,
    channel_id: Option<&'a str>,
    dm_id: Option<&'a str>,
}

// Reject an excess element before decoding its body. A derived struct also
// accepts positional arrays, whereas the Dart models require JSON objects.
struct NextItem {
    allowed: bool,
}

impl<'de> DeserializeSeed<'de> for NextItem {
    type Value = Item<'de>;

    fn deserialize<D: Deserializer<'de>>(self, de: D) -> Result<Self::Value, D::Error> {
        if !self.allowed {
            return Err(D::Error::custom("history page too large"));
        }
        de.deserialize_map(self)
    }
}

impl<'de> Visitor<'de> for NextItem {
    type Value = Item<'de>;

    fn expecting(&self, out: &mut fmt::Formatter) -> fmt::Result {
        out.write_str("history message object")
    }

    fn visit_map<A: MapAccess<'de>>(self, map: A) -> Result<Self::Value, A::Error> {
        Item::deserialize(serde::de::value::MapAccessDeserializer::new(map))
    }
}

#[derive(Deserialize)]
#[serde(field_identifier, rename_all = "snake_case")]
enum Field {
    Type,
    Code,
    Messages,
    #[serde(other)]
    Extension,
}

#[derive(Clone, Copy)]
struct History<'a> {
    target: &'a Target,
    limit: usize,
    before: Option<&'a str>,
}

struct Envelope<'a> {
    page: History<'a>,
    failed_before_type: &'a mut bool,
}

pub(super) fn validate(
    line: &str,
    target: &Target,
    limit: u32,
    before: Option<&str>,
) -> Result<(), Fault> {
    if !(1..=MAX_HISTORY).contains(&limit) {
        return Err(Fault::Invalid);
    }
    let page = History {
        target,
        limit: limit as usize,
        before,
    };
    let mut de = serde_json::Deserializer::from_str(line);
    let mut failed_before_type = false;
    let envelope = Envelope {
        page,
        failed_before_type: &mut failed_before_type,
    };
    if de.deserialize_map(envelope).and_then(|_| de.end()).is_ok() {
        return Ok(());
    }
    if failed_before_type {
        // An unknown extension on a server error may also be called
        // "messages". Only this ambiguous failure needs a second header
        // pass. Successful pages use one pass in either field order.
        #[derive(Deserialize)]
        struct ErrorHeader<'a> {
            #[serde(rename = "type")]
            kind: &'a str,
            code: &'a str,
            #[serde(rename = "messages")]
            _messages: IgnoredAny,
        }
        let error: ErrorHeader<'_> = serde_json::from_str(line).map_err(|_| Fault::Invalid)?;
        if error.kind == "error" && !error.code.is_empty() {
            return Ok(());
        }
    }
    Err(Fault::Invalid)
}

impl<'de> DeserializeSeed<'de> for History<'_> {
    type Value = ();

    fn deserialize<D: Deserializer<'de>>(self, de: D) -> Result<(), D::Error> {
        de.deserialize_seq(self)
    }
}

impl<'de> Visitor<'de> for Envelope<'_> {
    type Value = ();

    fn expecting(&self, out: &mut fmt::Formatter) -> fmt::Result {
        out.write_str("history response with a bounded message array")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<(), A::Error> {
        let mut kind = None;
        let mut code = None;
        let mut messages_seen = false;
        while let Some(field) = map.next_key::<Field>()? {
            match field {
                Field::Type => {
                    if kind.is_some() {
                        return Err(A::Error::duplicate_field("type"));
                    }
                    kind = Some(map.next_value::<&str>()?);
                }
                Field::Code => {
                    if code.is_some() {
                        return Err(A::Error::duplicate_field("code"));
                    }
                    code = Some(map.next_value::<Option<&str>>()?);
                }
                Field::Messages => {
                    if messages_seen {
                        return Err(A::Error::duplicate_field("messages"));
                    }
                    messages_seen = true;
                    match kind {
                        Some("history") | None => {
                            let parsed = map.next_value_seed(self.page);
                            *self.failed_before_type = kind.is_none() && parsed.is_err();
                            parsed?;
                        }
                        Some(_) => {
                            map.next_value::<IgnoredAny>()?;
                        }
                    }
                }
                Field::Extension => {
                    map.next_value::<IgnoredAny>()?;
                }
            }
        }
        match kind {
            Some("history") if messages_seen => Ok(()),
            Some("error") if code.flatten().is_some_and(|s| !s.is_empty()) => Ok(()),
            _ => Err(A::Error::custom("invalid history response")),
        }
    }
}

impl<'de> Visitor<'de> for History<'_> {
    type Value = ();

    fn expecting(&self, out: &mut fmt::Formatter) -> fmt::Result {
        out.write_str("bounded history message array")
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut rows: A) -> Result<(), A::Error> {
        // Only sort the borrowed IDs, never the source rows. The protocol
        // caps this scratch space at 100 string references per page.
        let mut ids = [""; MAX_ITEMS];
        let mut count = 0;
        while let Some(item) = rows.next_element_seed(NextItem {
            allowed: count < self.limit,
        })? {
            let correct_scope = match self.target {
                Target::Channel(id) => item.channel_id == Some(id.as_str()) && item.dm_id.is_none(),
                Target::Dialog(id) => item.dm_id == Some(id.as_str()) && item.channel_id.is_none(),
            };
            if !correct_scope || !valid_id(item.message_id) || Some(item.message_id) == self.before
            {
                return Err(A::Error::custom("invalid history scope or cursor"));
            }
            ids[count] = item.message_id;
            count += 1;
        }
        let filled = &mut ids[..count];
        filled.sort_unstable();
        if filled.windows(2).any(|pair| pair[0] == pair[1]) {
            return Err(A::Error::custom("duplicate history message"));
        }
        Ok(())
    }
}

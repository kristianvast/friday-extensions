use std::collections::BTreeMap;
use std::env;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::Duration;

use friday_ext_common::http::build_client_with_env_proxy;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use url::Url;

use crate::calendar::CivilDate;

const COCOA_EPOCH_OFFSET_SECS: i64 = 978_307_200;

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct CalendarAgendaItem {
    pub time: String,
    pub title: String,
    pub account: String,
    pub all_day: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ReminderAgendaItem {
    pub id: String,
    pub time: String,
    pub text: String,
    #[serde(rename = "repeat")]
    pub repeat_rule: String,
    pub prompt: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SavedGemItem {
    pub title: String,
    pub collection: String,
    pub source: String,
    pub snippet: String,
}

#[derive(Debug, Clone)]
pub struct DayAgenda {
    pub day_key: String,
    pub events: Vec<CalendarAgendaItem>,
    pub reminders: Vec<ReminderAgendaItem>,
    pub morning_brief: Option<String>,
    pub evening_wrap: Option<String>,
    pub saved_item: Option<SavedGemItem>,
    pub note: Option<String>,
    pub calendar_connected: bool,
}

impl DayAgenda {
    pub fn to_json(&self) -> Value {
        let mut map = serde_json::Map::new();
        map.insert("date".to_owned(), json!(self.day_key));
        map.insert(
            "calendar_connected".to_owned(),
            json!(self.calendar_connected),
        );
        map.insert("events".to_owned(), json!(self.events));
        map.insert("reminders".to_owned(), json!(self.reminders));
        if let Some(ref b) = self.morning_brief
            && !b.is_empty()
        {
            map.insert("morning_brief".to_owned(), json!(b));
        }
        if let Some(ref e) = self.evening_wrap
            && !e.is_empty()
        {
            map.insert("evening_wrap".to_owned(), json!(e));
        }
        if let Some(ref s) = self.saved_item {
            map.insert("saved_item".to_owned(), json!(s));
        }
        if let Some(ref n) = self.note
            && !n.is_empty()
        {
            map.insert("note".to_owned(), json!(n));
        }
        Value::Object(map)
    }
}

pub fn friday_home() -> PathBuf {
    if let Ok(raw) = env::var("FRIDAY_HOME")
        && !raw.trim().is_empty()
    {
        return PathBuf::from(raw);
    }
    dirs::data_dir()
        .unwrap_or_else(|| PathBuf::from("."))
        .join("Friday")
}

pub fn config_path() -> PathBuf {
    if let Ok(raw) = env::var("FRIDAY_DAYPAD_CONFIG")
        && !raw.trim().is_empty()
    {
        return PathBuf::from(raw);
    }
    friday_home().join("daypad.json")
}

fn is_offline() -> bool {
    env::var("FRIDAY_DAYPAD_OFFLINE").is_ok_and(|v| v == "1")
        || env::var("FRIDAY_DAYPAD_HEADLESS").is_ok_and(|v| v == "1")
}

pub fn read_agenda(
    date: CivilDate,
    red_pen_note: Option<String>,
    include_saved: bool,
    fetch_calendar: bool,
) -> DayAgenda {
    let home = friday_home();
    let day_key = date.format_key();
    let (reminders, morning_brief, evening_wrap) = read_proactive(&home, date, &day_key);
    let saved_item = if include_saved {
        pick_saved_gem(&home, &day_key)
    } else {
        None
    };
    let secrets = read_secrets(&home);
    let accounts = connected_accounts(&secrets);
    let events = if fetch_calendar && !accounts.is_empty() && !is_offline() {
        fetch_calendar_events(&secrets, &accounts, date)
    } else {
        Vec::new()
    };

    DayAgenda {
        day_key,
        events,
        reminders,
        morning_brief,
        evening_wrap,
        saved_item,
        note: red_pen_note,
        calendar_connected: !accounts.is_empty(),
    }
}

fn parse_timestamp_to_date_and_hhmm(val: &Value) -> Option<(CivilDate, String)> {
    if let Some(cocoa_secs) = val.as_f64() {
        #[expect(
            clippy::cast_possible_truncation,
            reason = "unix timestamp fits in i64"
        )]
        let unix_secs = cocoa_secs.round() as i64 + COCOA_EPOCH_OFFSET_SECS;
        let date = CivilDate::from_unix_days(unix_secs.div_euclid(86_400));
        let sod = unix_secs.rem_euclid(86_400);
        let h = sod / 3600;
        let m = (sod % 3600) / 60;
        return Some((date, format!("{h:02}:{m:02}")));
    }
    if let Some(s) = val.as_str() {
        let date_part = s.get(0..10)?;
        let date = CivilDate::parse(date_part)?;
        let hhmm = s
            .get(11..16)
            .map_or_else(|| "09:00".to_owned(), ToOwned::to_owned);
        return Some((date, hhmm));
    }
    None
}

fn read_proactive(
    home: &Path,
    target: CivilDate,
    target_key: &str,
) -> (Vec<ReminderAgendaItem>, Option<String>, Option<String>) {
    let path = home.join("proactive.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return (Vec::new(), None, None);
    };
    let Ok(root) = serde_json::from_str::<Value>(&raw) else {
        return (Vec::new(), None, None);
    };

    let mut reminders = Vec::new();
    if let Some(items) = root.get("reminders").and_then(Value::as_array) {
        for item in items {
            let Some(at_val) = item.get("at") else {
                continue;
            };
            let Some((r_date, hhmm)) = parse_timestamp_to_date_and_hhmm(at_val) else {
                continue;
            };
            let repeat_rule = item
                .get("repeat")
                .and_then(Value::as_str)
                .unwrap_or("none")
                .to_owned();
            let matches = r_date == target
                || (target >= r_date && repeat_rule == "daily")
                || (target >= r_date
                    && repeat_rule == "weekly"
                    && r_date.weekday_monday0() == target.weekday_monday0());
            if !matches {
                continue;
            }
            let id = item
                .get("id")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned();
            let text = item
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_owned();
            let prompt = item.get("prompt").and_then(Value::as_bool).unwrap_or(false);
            reminders.push(ReminderAgendaItem {
                id,
                time: hhmm,
                text,
                repeat_rule,
                prompt,
            });
        }
    }
    reminders.sort_by(|a, b| a.time.cmp(&b.time));

    let mut morning_brief = None;
    let mut evening_wrap = None;
    if let Some(history) = root.get("history").and_then(Value::as_array) {
        for msg in history.iter().rev() {
            let Some(at_val) = msg.get("at") else {
                continue;
            };
            let Some((m_date, _)) = parse_timestamp_to_date_and_hhmm(at_val) else {
                continue;
            };
            if m_date.format_key() != target_key {
                continue;
            }
            let kind = msg.get("kind").and_then(Value::as_str).unwrap_or("");
            let text = msg
                .get("text")
                .and_then(Value::as_str)
                .unwrap_or("")
                .trim()
                .to_owned();
            if kind == "morning" && morning_brief.is_none() && !text.is_empty() {
                morning_brief = Some(text);
            } else if kind == "evening" && evening_wrap.is_none() && !text.is_empty() {
                evening_wrap = Some(text);
            }
        }
    }

    (reminders, morning_brief, evening_wrap)
}

fn pick_saved_gem(home: &Path, day_key: &str) -> Option<SavedGemItem> {
    let dir = home.join("memory").join("notes");
    let entries = fs::read_dir(&dir).ok()?;
    let mut paths: Vec<PathBuf> = entries
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| p.extension().and_then(|s| s.to_str()) == Some("md"))
        .collect();
    paths.sort();

    let mut saved = Vec::new();
    for path in paths {
        if let Ok(content) = fs::read_to_string(&path)
            && let Some(item) = parse_saved_note(&content)
        {
            saved.push(item);
        }
    }
    if saved.is_empty() {
        return None;
    }

    let mut hash: u64 = 14_695_981_039_346_656_037;
    for byte in day_key.as_bytes() {
        hash ^= u64::from(*byte);
        hash = hash.wrapping_mul(1_099_511_628_211);
    }
    let idx = usize::try_from(hash % u64::try_from(saved.len()).unwrap_or(1)).unwrap_or(0);
    saved.into_iter().nth(idx)
}

fn parse_saved_note(content: &str) -> Option<SavedGemItem> {
    let mut lines = content.lines();
    if lines.next()?.trim() != "---" {
        return None;
    }
    let mut fm: BTreeMap<String, String> = BTreeMap::new();
    let mut body_lines = Vec::new();
    let mut in_fm = true;
    for line in lines {
        if in_fm {
            if line.trim() == "---" {
                in_fm = false;
                continue;
            }
            if let Some((k, v)) = line.split_once(':') {
                let val = v.trim().trim_matches('"').trim_matches('\'').to_owned();
                fm.insert(k.trim().to_ascii_lowercase(), val);
            }
        } else {
            body_lines.push(line.trim());
        }
    }
    if fm.get("kind").map(String::as_str) != Some("saved") {
        return None;
    }
    let body = body_lines
        .into_iter()
        .filter(|l| !l.is_empty())
        .collect::<Vec<_>>()
        .join(" ");
    let title = fm
        .get("title")
        .filter(|s| !s.is_empty())
        .cloned()
        .unwrap_or_else(|| body.chars().take(48).collect());
    if title.is_empty() {
        return None;
    }
    Some(SavedGemItem {
        title,
        collection: fm
            .get("collection")
            .cloned()
            .unwrap_or_else(|| "Saved".to_owned()),
        source: fm.get("source").cloned().unwrap_or_default(),
        snippet: body.chars().take(96).collect(),
    })
}

fn read_secrets(home: &Path) -> BTreeMap<String, String> {
    let path = home.join("secrets.json");
    let Ok(raw) = fs::read_to_string(&path) else {
        return BTreeMap::new();
    };
    serde_json::from_str(&raw).unwrap_or_default()
}

fn connected_accounts(secrets: &BTreeMap<String, String>) -> Vec<String> {
    secrets
        .get("google-calendar-accounts")
        .map(|raw| {
            raw.split(',')
                .map(|s| s.trim().to_ascii_lowercase())
                .filter(|acc| {
                    !acc.is_empty()
                        && secrets
                            .get(&format!("google-calendar-refresh:{acc}"))
                            .is_some_and(|r| !r.is_empty())
                })
                .collect()
        })
        .unwrap_or_default()
}

fn fetch_calendar_events(
    secrets: &BTreeMap<String, String>,
    accounts: &[String],
    date: CivilDate,
) -> Vec<CalendarAgendaItem> {
    let Ok(client) = build_client_with_env_proxy(Duration::from_secs(8)) else {
        return Vec::new();
    };
    let time_min = format!("{}T00:00:00Z", date.format_key());
    let time_max = format!("{}T00:00:00Z", date.add_days(1).format_key());
    let mut events = Vec::new();

    for account in accounts {
        let Some(token) = exchange_refresh_token(&client, account, secrets) else {
            continue;
        };
        let Ok(mut url) =
            Url::parse("https://www.googleapis.com/calendar/v3/calendars/primary/events")
        else {
            continue;
        };
        url.query_pairs_mut()
            .append_pair("timeMin", &time_min)
            .append_pair("timeMax", &time_max)
            .append_pair("singleEvents", "true")
            .append_pair("orderBy", "startTime")
            .append_pair("maxResults", "12");

        let Ok(resp) = client.get(url).bearer_auth(&token).send() else {
            continue;
        };
        if !resp.status().is_success() {
            continue;
        }
        let Ok(body) = resp.json::<Value>() else {
            continue;
        };
        let Some(items) = body.get("items").and_then(Value::as_array) else {
            continue;
        };
        for item in items {
            if item.get("status").and_then(Value::as_str) == Some("cancelled") {
                continue;
            }
            let title = item
                .get("summary")
                .and_then(Value::as_str)
                .unwrap_or("(Untitled)")
                .trim()
                .to_owned();
            let start = item.get("start");
            if let Some(dt) = start
                .and_then(|s| s.get("dateTime"))
                .and_then(Value::as_str)
            {
                let hhmm = dt
                    .get(11..16)
                    .map_or_else(|| "09:00".to_owned(), ToOwned::to_owned);
                events.push(CalendarAgendaItem {
                    time: hhmm,
                    title,
                    account: account.clone(),
                    all_day: false,
                });
            } else if start
                .and_then(|s| s.get("date"))
                .and_then(Value::as_str)
                .is_some()
            {
                events.push(CalendarAgendaItem {
                    time: "All day".to_owned(),
                    title,
                    account: account.clone(),
                    all_day: true,
                });
            }
        }
    }

    events.sort_by(|a, b| a.time.cmp(&b.time));
    events
}

fn exchange_refresh_token(
    client: &reqwest::blocking::Client,
    account: &str,
    secrets: &BTreeMap<String, String>,
) -> Option<String> {
    let (_, domain) = account.split_once('@')?;
    let refresh = secrets.get(&format!("google-calendar-refresh:{account}"))?;
    let client_id = secrets.get(&format!("google-client-id:{domain}"))?;
    let client_secret = secrets
        .get(&format!("google-client-secret:{domain}"))
        .map_or("", String::as_str);

    let form_body = url::form_urlencoded::Serializer::new(String::new())
        .append_pair("grant_type", "refresh_token")
        .append_pair("refresh_token", refresh.as_str())
        .append_pair("client_id", client_id.as_str())
        .append_pair("client_secret", client_secret)
        .finish();

    let resp = client
        .post("https://oauth2.googleapis.com/token")
        .header("Content-Type", "application/x-www-form-urlencoded")
        .body(form_body)
        .send()
        .ok()?;
    if !resp.status().is_success() {
        return None;
    }
    let body: Value = resp.json().ok()?;
    let token = body.get("access_token")?.as_str()?.to_owned();
    if token.is_empty() { None } else { Some(token) }
}

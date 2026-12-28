//! 番茄评论真实上游冒烟测试（issue #4）。
//!
//! 默认不跑（`#[ignore]`），只在联调时显式触发：
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test comments_live -- --ignored --nocapture
//! ```
//!
//! 只打印状态码、条数和字段名，不打印用户昵称与评论正文。

mod common;

use common::{build_server, TempDir};
use fqapi_core::endpoints::{router::match_rest_path, Params, Server};
use serde_json::Value;

const EMPTY_POOL: &str = r#"{"android":[],"last_update":""}"#;

async fn call(srv: &Server, path: &str, pairs: &[(&str, &str)]) -> Result<Value, String> {
    let q = Params::from_pairs(
        pairs
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect(),
    );
    let m = match_rest_path(path, &q).ok_or("no route")?;
    let handler = srv.handler(m.api).ok_or("no handler")?;
    handler(&srv.ctx, &m.params)
        .await
        .map_err(|e| format!("{e:?}"))
}

fn brief(v: &Value) -> String {
    let keys = |v: &Value| {
        v.as_object()
            .map(|o| o.keys().cloned().collect::<Vec<_>>().join(","))
            .unwrap_or_else(|| "-".to_string())
    };
    let data = &v["data"];
    let rows = ["data_list", "comment", "comments", "reply_list"]
        .iter()
        .find_map(|k| data[*k].as_array().map(|a| format!("{k}:{}", a.len())))
        .unwrap_or_else(|| "none".to_string());
    format!(
        "code={}{} msg={}{} top=[{}] data=[{}] rows={rows} info={}",
        v["code"],
        v["Code"],
        v["message"],
        v["Message"],
        keys(v),
        keys(data),
        data["common_list_info"]
    )
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_paragraph_and_book_comments() {
    let dir = TempDir::new("comments-live");
    let srv = build_server(&dir, None, &[], &[], EMPTY_POOL).await;
    let book = std::env::var("FQ_LIVE_BOOK").unwrap_or("7143038691944959011".to_string());

    let dir_payload = call(&srv, &format!("/api/v1/books/{book}/directory"), &[]).await;
    let dir_payload = dir_payload.expect("directory");
    let mut found = None;
    fn walk(v: &Value, out: &mut Option<(String, String)>) {
        if out.is_some() {
            return;
        }
        match v {
            Value::Object(o) => {
                let id = o.get("item_id").or(o.get("itemId"));
                if let (Some(id), Some(ver)) = (id.and_then(|v| v.as_str()), o.get("version")) {
                    let ver = ver.as_str().map(str::to_string).unwrap_or(ver.to_string());
                    *out = Some((id.to_string(), ver));
                    return;
                }
                o.values().for_each(|v| walk(v, out));
            }
            Value::Array(a) => a.iter().for_each(|v| walk(v, out)),
            _ => {}
        }
    }
    walk(&dir_payload, &mut found);
    let (item, version) = found.expect("chapter with version");
    println!("chapter={item} version={version}");

    match call(
        &srv,
        &format!("/api/v1/books/{book}/comments"),
        &[("count", "10")],
    )
    .await
    {
        Ok(v) => println!("book comments: {}", brief(&v)),
        Err(e) => println!("book comments ERR {e}"),
    }
    match call(
        &srv,
        &format!("/api/v1/books/{book}/reviews"),
        &[("count", "10")],
    )
    .await
    {
        Ok(v) => println!("book reviews: {}", brief(&v)),
        Err(e) => println!("book reviews ERR {e}"),
    }
    let ideas = call(
        &srv,
        &format!("/api/v1/chapters/{item}/reviews"),
        &[("item_version", version.as_str())],
    )
    .await;
    let mut para = "0".to_string();
    match &ideas {
        Ok(v) => {
            println!("ideas: {}", brief(v));
            if let Some(list) = v["data"]["data_list"].as_array().and_then(|l| l.first()) {
                println!(
                    "first idea keys {:?}",
                    list.as_object().map(|o| o.keys().collect::<Vec<_>>())
                );
            }
            // 取段评数最多的一段。
            if let Some(map) = v["data"]["idea_data"]
                .as_object()
                .or(v["data"]["data"].as_object())
            {
                println!("idea paragraphs: {}", map.len());
            }
            if let Ok(p) = std::env::var("FQ_LIVE_PARA") {
                para = p;
            }
        }
        Err(e) => println!("ideas ERR {e}"),
    }
    for _ in 0..2 {
        let r = call(
            &srv,
            &format!("/api/v1/books/{book}/reviews"),
            &[
                ("group_id", item.as_str()),
                ("group_type", "15"),
                ("comment_source", "2"),
                ("comment_type", "1"),
                ("server_channel", "38"),
                ("para_index", para.as_str()),
                ("item_version", version.as_str()),
                ("count", "20"),
            ],
        )
        .await;
        match r {
            Ok(v) => {
                println!("paragraph {para}: {}", brief(&v));
                live_replies(&srv, book.as_str(), &item, &version, &para, &v).await;
            }
            Err(e) => println!("paragraph ERR {e}"),
        }
    }
}

/// 取回复数最多的一条段评，按客户端的四元组请求两页回复。
async fn live_replies(srv: &Server, book: &str, item: &str, version: &str, para: &str, v: &Value) {
    let rows = v["data"]["data_list"]
        .as_array()
        .cloned()
        .unwrap_or_default();
    let best = rows
        .iter()
        .map(|r| {
            if r["comment"].is_object() {
                &r["comment"]
            } else {
                r
            }
        })
        .max_by_key(|r| {
            let common = if r["common"].is_object() {
                &r["common"]
            } else {
                *r
            };
            common["reply_count"]
                .as_i64()
                .or(r["stat"]["reply_count"].as_i64())
                .unwrap_or(0)
        });
    let Some(id) = best.and_then(|r| first_string(r, "comment_id")) else {
        println!("replies: no comment id");
        return;
    };
    let mut cursor = String::new();
    for page in 1..=2 {
        let r = call(
            srv,
            &format!("/api/v1/comments/{id}/replies"),
            &[
                ("book_id", book),
                ("group_id", item),
                ("comment_source", "503"),
                ("comment_type", "1"),
                ("group_type", "1"),
                ("server_channel", "38"),
                ("item_id", item),
                ("item_version", version),
                ("para_index", para),
                ("count", "5"),
                ("cursor", cursor.as_str()),
            ],
        )
        .await;
        match r {
            Ok(v) => {
                let info = &v["data"]["comment_list_info"];
                println!(
                    "replies page {page}: {} has_more={} total={}",
                    brief(&v),
                    info["has_more"],
                    info["total"]
                );
                cursor = info["cursor"].as_str().unwrap_or_default().to_string();
            }
            Err(e) => println!("replies ERR {e}"),
        }
        if cursor.is_empty() {
            return;
        }
    }
}

fn first_string(v: &Value, key: &str) -> Option<String> {
    match v {
        Value::Object(o) => o
            .get(key)
            .and_then(|v| {
                v.as_str()
                    .map(str::to_string)
                    .or(v.as_i64().map(|n| n.to_string()))
            })
            .filter(|s| s.len() > 10)
            .or_else(|| o.values().find_map(|v| first_string(v, key))),
        Value::Array(a) => a.iter().find_map(|v| first_string(v, key)),
        _ => None,
    }
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_playlet_comments() {
    let dir = TempDir::new("playlet-comments-live");
    let srv = build_server(&dir, None, &[], &[], EMPTY_POOL).await;
    let feed = call(
        &srv,
        "/api/v1/recommend/series-feed",
        &[
            ("cell_id", "7470092475068071998"),
            ("tab_type", "26"),
            ("selected_items", "playlet"),
        ],
    )
    .await;
    let feed = feed.expect("series feed");
    let series = std::env::var("FQ_LIVE_SERIES")
        .ok()
        .or_else(|| first_string(&feed, "series_id"))
        .or_else(|| first_string(&feed, "book_id"))
        .expect("series id");
    let vid = first_string(&feed, "vid").unwrap_or_default();
    println!("series={series} vid={vid}");
    let routes = [
        (format!("/api/v1/series/{series}/comments"), "count"),
        (format!("/api/v1/series/{series}/hot-comments"), "vid"),
        (format!("/api/v1/videos/{vid}/danmaku"), "series_id"),
    ];
    for (path, key) in &routes {
        let value = if *key == "count" {
            "10"
        } else {
            series.as_str()
        };
        match call(&srv, path, &[(*key, value)]).await {
            Ok(v) => println!("{path}: {}", brief(&v)),
            Err(e) => println!("{path} ERR {e}"),
        }
    }
    let book = "7143038691944959011";
    let batch = format!("{series},{series}");
    let extras = [
        (
            "/api/v1/series/batch".to_string(),
            ("series_ids", batch.as_str()),
        ),
        (format!("/api/v1/books/{book}/strategy"), ("k", "")),
        (
            "/api/v1/recommend/read-progress".to_string(),
            ("landing_tab_type", "16"),
        ),
        ("/api/v1/comments/config".to_string(), ("book_id", book)),
    ];
    for (path, pair) in &extras {
        match call(&srv, path, &[*pair]).await {
            Ok(v) => println!(
                "{path}: {}",
                brief(&v).chars().take(420).collect::<String>()
            ),
            Err(e) => println!("{path} ERR {}", e.chars().take(300).collect::<String>()),
        }
    }
}

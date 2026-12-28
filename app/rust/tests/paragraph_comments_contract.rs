//! 段评取数与回复参数契约（issue #4）。
//!
//! 旧 `comment/list` 对段评回 HTTP 200 + `{"Code":110001}`。这里固定住：
//! 失败时改走 `idea/comment_list` 并归一成旧形状；备用也失败时保留原始错误；
//! 书评请求不受影响。

mod common;

use common::{
    build_server, identity_setup_reply, is_identity_setup, pool_json, query_map, MockReply,
    MockUpstream, Recorded, TempDir,
};
use fqapi_core::dispatch::{dispatch, Request};
use serde_json::{json, Value};

const IDEA_PATH: &str = "/reading/ugc/idea/comment_list/v";
const PARAGRAPH: &str = "book_id=100&group_id=200&group_type=15&comment_source=2&comment_type=1\
    &server_channel=38&para_index=3&item_version=v1&count=20";

fn dead_envelope() -> Value {
    json!({"Code": 110001, "Message": "未知异常", "BaseResp": {"StatusCode": 110001}})
}

async fn run<F>(name: &str, path: &str, query: &str, reply: F) -> (u16, Value, Vec<Recorded>)
where
    F: Fn(&Recorded) -> MockReply + Send + Sync + 'static,
{
    let upstream =
        MockUpstream::start(move |r| identity_setup_reply(r).unwrap_or_else(|| reply(r))).await;
    let dir = TempDir::new(name);
    let server = build_server(&dir, Some(upstream.origin.clone()), &[], &[], &pool_json(5)).await;
    let response = dispatch(
        &server,
        &Request {
            method: "GET".to_string(),
            path: path.to_string(),
            query: query.to_string(),
            body: Vec::new(),
            headers: Vec::new(),
        },
    )
    .await;
    let status = response.status;
    let bytes = response.into_bytes().await.expect("body");
    let payload = serde_json::from_slice(&bytes).expect("json body");
    let requests = upstream
        .requests()
        .into_iter()
        .filter(|r| !is_identity_setup(r))
        .collect();
    (status, payload, requests)
}

#[tokio::test]
async fn dead_primary_falls_back_and_keeps_the_old_shape() {
    let query = format!("{PARAGRAPH}&cursor=20");
    let (status, payload, requests) =
        run("para-fallback", "/api/v1/books/100/reviews", &query, |r| {
            if r.path != IDEA_PATH {
                return MockReply::json(dead_envelope());
            }
            MockReply::json(json!({
                "code": 0,
                "data": {
                    "count": 41, "has_more": true, "next_offset": 40,
                    "comments": [{
                        "comment_id": "c1", "group_id": "g1", "text": "好看",
                        "create_timestamp": 1700000000, "digg_count": 7, "reply_count": 2,
                        "has_author_digg": true, "permission_executed_by": {},
                        "image_url": ["https://img.example/s.webp"],
                        "expand_image_url": ["https://img.example/l.webp"],
                        "user_info": {
                            "user_id": "u1", "user_name": "读者",
                            "user_avatar": "https://img.example/a.webp", "is_author": true,
                        },
                    }, {"comment_id": "c2", "text": "第二条", "permission_executed_by": 1}],
                },
            }))
        })
        .await;

    assert_eq!(status, 200);
    assert_eq!(payload["code"], 0);
    assert_eq!(
        payload["data"]["common_list_info"],
        json!({"total": 41, "has_more": true, "cursor": "40"})
    );
    let first = &payload["data"]["data_list"][0]["comment"];
    assert_eq!(first["comment_id"], "c1");
    assert_eq!(first["group_id"], "g1");
    assert_eq!(first["has_author_digg"], 1);
    assert_eq!(first["permission_executed_by"], 0);
    assert_eq!(first["stat"], json!({"digg_count": 7, "reply_count": 2}));
    let common = &first["common"];
    assert_eq!(common["content"]["text"], "好看");
    assert_eq!(
        common["content"]["image_data_list"]["image_data"],
        json!([{"web_url": "https://img.example/l.webp"}])
    );
    assert_eq!(common["create_timestamp"], 1700000000);
    assert_eq!(common["user_info"]["base_info"]["user_name"], "读者");
    assert_eq!(common["user_info"]["user_tag"]["is_author"], true);
    let second = &payload["data"]["data_list"][1]["comment"];
    assert_eq!(second["group_id"], "200", "缺 group_id 时用章节 id");
    assert_eq!(second["permission_executed_by"], 1);

    let fallback = requests.last().expect("fallback request");
    assert_eq!(fallback.method, "GET");
    let q = query_map(&fallback.query);
    for (key, value) in [
        ("book_id", "100"),
        ("item_id", "200"),
        ("item_version", "v1"),
        ("para_index", "3"),
        ("count", "20"),
        ("offset", "20"),
        ("sort", "1"),
    ] {
        assert_eq!(q.get(key).map(String::as_str), Some(value), "{key}");
    }
}

#[tokio::test]
async fn healthy_primary_is_returned_untouched() {
    let body = json!({"code": 0, "data": {"data_list": [], "common_list_info": {"total": 0}}});
    let expected = body.clone();
    let (_, payload, requests) = run(
        "para-primary",
        "/api/v1/books/100/reviews",
        PARAGRAPH,
        move |_| MockReply::json(body.clone()),
    )
    .await;
    assert_eq!(payload, expected);
    assert!(requests.iter().all(|r| r.path != IDEA_PATH));
}

#[tokio::test]
async fn both_failures_keep_the_original_error() {
    let (status, payload, requests) = run(
        "para-both-dead",
        "/api/v1/books/100/reviews",
        PARAGRAPH,
        |r| {
            if r.path == IDEA_PATH {
                MockReply::json(json!({"code": 103001, "message": "invalid param"}))
            } else {
                MockReply::json(dead_envelope())
            }
        },
    )
    .await;
    assert_eq!(status, 200);
    assert_eq!(payload["Code"], 110001);
    assert_eq!(payload["Message"], "未知异常");
    assert!(requests.iter().any(|r| r.path == IDEA_PATH));
}

#[tokio::test]
async fn empty_fallback_page_is_a_real_empty_page() {
    let (_, payload, _) = run("para-empty", "/api/v1/books/100/reviews", PARAGRAPH, |r| {
        if r.path == IDEA_PATH {
            MockReply::json(json!({"code": 0, "data": {"count": 0, "has_more": false}}))
        } else {
            MockReply::json(dead_envelope())
        }
    })
    .await;
    assert_eq!(payload["code"], 0);
    assert_eq!(payload["data"]["data_list"], json!([]));
    assert_eq!(payload["data"]["common_list_info"]["has_more"], false);
}

#[tokio::test]
async fn book_reviews_never_use_the_paragraph_fallback() {
    let (_, payload, requests) = run(
        "book-review-dead",
        "/api/v1/books/100/reviews",
        "count=10",
        |_| MockReply::json(dead_envelope()),
    )
    .await;
    assert_eq!(payload["Code"], 110001);
    assert!(requests.iter().all(|r| r.path != IDEA_PATH));
}

#[tokio::test]
async fn dead_series_comments_use_the_book_comment_endpoint() {
    for (path, count) in [
        ("/api/v1/series/300/comments", "10"),
        ("/api/v1/series/300/hot-comments", "20"),
    ] {
        let (_, payload, requests) = run("series-fallback", path, "vid=400&count=10", |r| {
            if r.path != "/reading/ugc/novel_comment/book/v/" {
                return MockReply::json(dead_envelope());
            }
            MockReply::json(json!({
                "code": 0,
                "data": {
                    "comment_cnt": 5, "has_more": false, "next_offset": 5,
                    "comment": [{"comment_id": "s1", "text": "好剧", "digg_count": 3,
                                 "user_info": {"user_name": "观众"}}],
                },
            }))
        })
        .await;
        let data = &payload["data"];
        assert_eq!(data["common_list_info"]["total"], 5, "{path}");
        assert_eq!(data["common_list_info"]["has_more"], false);
        let comment = &data["data_list"][0]["comment"];
        assert_eq!(comment["common"]["content"]["text"], "好剧");
        assert_eq!(comment["stat"]["digg_count"], 3);
        let q = query_map(&requests.last().unwrap().query);
        assert_eq!(q.get("book_id").map(String::as_str), Some("300"));
        assert_eq!(q.get("count").map(String::as_str), Some(count));
    }
}

#[tokio::test]
async fn reply_namespace_and_cursor_are_forwarded() {
    let ok = |_: &Recorded| MockReply::json(json!({"code": 0, "data": {"reply_list": []}}));
    let (_, _, requests) = run(
        "reply-paragraph",
        "/api/v1/comments/c1/replies",
        "group_id=200&book_id=100&comment_source=503&comment_type=1&group_type=1\
         &server_channel=38&item_id=200&para_index=0&item_version=v1&count=5\
         &cursor=opaque%2Bnext%2F%3D",
        ok,
    )
    .await;
    let body: Value = serde_json::from_slice(&requests.last().unwrap().body).unwrap();
    assert_eq!(body["comment_source"], 503);
    assert_eq!(body["comment_type"], 1);
    assert_eq!(body["server_channel"], 38);
    assert_eq!(body["cursor"], "opaque+next/=");
    assert_eq!(
        body["business_param"],
        json!({"book_id": "100", "need_count": false, "item_id": "200",
               "item_version": "v1", "para_index": 0})
    );

    // 书评回复的请求体保持原样。
    let (_, _, requests) = run(
        "reply-book",
        "/api/v1/comments/c1/replies",
        "group_id=100&book_id=100",
        ok,
    )
    .await;
    let body: Value = serde_json::from_slice(&requests.last().unwrap().body).unwrap();
    assert_eq!(
        body,
        json!({
            "business_param": {"book_id": "100", "need_count": true},
            "comment_id": "c1", "comment_source": 501, "comment_type": 2,
            "count": 20, "group_id": "100", "group_type": 1,
        })
    );
}

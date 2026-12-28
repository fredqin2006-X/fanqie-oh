//! 上游核心闭源后新增、客户端已在使用的几个小接口。
//!
//! 参数与响应形状取自上游公开的 API 文档；都是只读请求，失败时由客户端
//! 回退（批量详情逐条补、书末推荐不显示、评论开关按「显示」处理）。

use futures::future::BoxFuture;
use serde_json::{json, Value};

use crate::endpoints::base::{
    dragon_read_headers, dragon_read_json_headers, reading724_params, video_detail_headers,
    video_detail_url, Upstream, UpstreamMode, UpstreamRequestSpec, HOST_FQNOVEL,
};
use crate::endpoints::util::int_default;
use crate::endpoints::{Ctx, Params, Server};
use crate::error::{ApiError, ApiResult};

const READER_STRATEGY_PATH: &str = "/reading/reader/strategy/v";
const READ_PROGRESS_RECOMMEND_PATH: &str = "/reading/bookapi/read_progress/recommend/";
const COMMENT_USER_CONFIG_PATH: &str = "/novel/commentapi/user_config/get/v1/";
/// 官方一屏 5 部，超过会被上游拒绝。
const SERIES_BATCH_LIMIT: usize = 5;

fn is_numeric_id(id: &str) -> bool {
    !id.is_empty() && id.bytes().all(|b| b.is_ascii_digit())
}

/// `GET /api/v1/series/batch?series_ids=1,2` -> 批量剧集详情（列表级）。
fn series_batch<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let mut ids: Vec<String> = Vec::new();
        for id in params.get_str("series_ids").split(',').map(str::trim) {
            if id.is_empty() || ids.iter().any(|known| known == id) {
                continue;
            }
            if !is_numeric_id(id) {
                return Err(ApiError::BadRequest("series_ids必须是数字id".to_string()));
            }
            ids.push(id.to_string());
        }
        if ids.is_empty() {
            return Err(ApiError::BadRequest("缺少series_ids参数".to_string()));
        }
        if ids.len() > SERIES_BATCH_LIMIT {
            return Err(ApiError::BadRequest(format!(
                "series_ids最多{SERIES_BATCH_LIMIT}个"
            )));
        }
        let body = json!({
            "series_id": ids.join(","),
            "biz_param": {
                "device_level": 3,
                "need_all_video_definition": true,
                "need_mp4_align": false,
                "source": int_default(&params.get_str("source"), 5),
                "use_os_player": false,
                "video_id_type": int_default(&params.get_str("video_id_type"), 1),
            },
        });
        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                method: Some("POST".to_string()),
                raw_url: Some(video_detail_url().replace("/video_detail/", "/multi_video_detail/")),
                body: Some(
                    serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))?,
                ),
                headers: video_detail_headers(),
                ..Default::default()
            })
            .await
    })
}

/// `GET /api/v1/books/:book_id/strategy` -> 书末是否允许推荐。
fn reader_strategy<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        if !is_numeric_id(&book_id) {
            return Err(ApiError::BadRequest("缺少有效的book_id参数".to_string()));
        }
        let mut query = reading724_params();
        query.push(("book_id".to_string(), book_id));
        get(ctx, READER_STRATEGY_PATH, query).await
    })
}

/// `GET /api/v1/recommend/read-progress` -> 一本推荐书。
fn read_progress_recommend<'a>(
    ctx: &'a Ctx,
    params: &'a Params,
) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let mut query = reading724_params();
        query.push((
            "landing_tab_type".to_string(),
            int_default(&params.get_str("landing_tab_type"), 16).to_string(),
        ));
        get(ctx, READ_PROGRESS_RECOMMEND_PATH, query).await
    })
}

/// `GET /api/v1/comments/config?book_id=` -> 本书评论入口开关。
fn comment_user_config<'a>(ctx: &'a Ctx, params: &'a Params) -> BoxFuture<'a, ApiResult<Value>> {
    Box::pin(async move {
        let book_id = params.get_str("book_id");
        if !is_numeric_id(&book_id) {
            return Err(ApiError::BadRequest("缺少有效的book_id参数".to_string()));
        }
        let body = json!({
            "book_id": book_id,
            "comment_source": int_default(&params.get_str("comment_source"), 1501),
        });
        Upstream::new(ctx.up.clone())
            .json(&UpstreamRequestSpec {
                mode: UpstreamMode::DeviceSigned,
                method: Some("POST".to_string()),
                host: HOST_FQNOVEL.to_string(),
                path: COMMENT_USER_CONFIG_PATH.to_string(),
                params: reading724_params(),
                body: Some(
                    serde_json::to_vec(&body).map_err(|e| ApiError::Internal(e.to_string()))?,
                ),
                headers: dragon_read_json_headers(),
                ..Default::default()
            })
            .await
    })
}

async fn get(ctx: &Ctx, path: &str, params: Vec<(String, String)>) -> ApiResult<Value> {
    Upstream::new(ctx.up.clone())
        .json(&UpstreamRequestSpec {
            mode: UpstreamMode::DeviceSigned,
            host: HOST_FQNOVEL.to_string(),
            path: path.to_string(),
            params,
            headers: dragon_read_headers(),
            ..Default::default()
        })
        .await
}

pub fn register(s: &mut Server) {
    s.add_route("series_batch", series_batch);
    s.add_route("reader_strategy", reader_strategy);
    s.add_route("read_progress_recommend", read_progress_recommend);
    s.add_route("comment_user_config", comment_user_config);
}

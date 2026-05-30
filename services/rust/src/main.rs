use axum::{
    extract::{Query, State},
    http::StatusCode,
    response::{IntoResponse, Json},
    routing::{get, post},
    Router,
};
use flate2::write::GzEncoder;
use flate2::Compression;
use lazy_static::lazy_static;
use prometheus::{Encoder, IntCounterVec, Opts, Registry, TextEncoder};
use redis::AsyncCommands;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::{postgres::PgPoolOptions, PgPool};
use std::env;
use std::io::Write;
use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

#[derive(Clone)]
struct AppState {
    db: PgPool,
    redis: redis::Client,
    port: String,
}

#[derive(Serialize)]
struct JsonPayload {
    id: i32,
    name: String,
    active: bool,
    roles: Vec<String>,
}

#[derive(Deserialize)]
struct WriteRequest {
    operation: Option<String>,
    count: Option<i32>,
}

#[derive(Deserialize)]
struct DbReadQuery {
    #[serde(rename = "type")]
    op_type: Option<String>,
    page: Option<i32>,
    limit: Option<i32>,
}

#[derive(Deserialize)]
struct CpuQuery {
    #[serde(rename = "type")]
    op_type: Option<String>,
    n: Option<i32>,
}

#[derive(Deserialize)]
struct IoQuery {
    #[serde(rename = "type")]
    op_type: Option<String>,
}

lazy_static! {
    static ref REGISTRY: Registry = Registry::new();
    static ref HTTP_REQUESTS: IntCounterVec = IntCounterVec::new(
        Opts::new("benchmark_http_requests_total", "Total HTTP requests"),
        &["endpoint", "method"]
    )
    .unwrap();
}

#[tokio::main]
async fn main() {
    tracing_subscriber::fmt::init();
    REGISTRY.register(Box::new(HTTP_REQUESTS.clone())).unwrap();

    let port = env::var("PORT").unwrap_or_else(|_| "8080".into());
    let database_url = env::var("DATABASE_URL")
        .unwrap_or_else(|_| "postgres://benchmark:benchmark@localhost:5432/benchmark".into());
    let redis_url = env::var("REDIS_URL").unwrap_or_else(|_| "redis://127.0.0.1:6379".into());

    let db = PgPoolOptions::new()
        .max_connections(20)
        .connect(&database_url)
        .await
        .expect("postgres connection");

    let redis = redis::Client::open(redis_url).expect("redis client");

    let state = Arc::new(AppState {
        db,
        redis,
        port: port.clone(),
    });

    let app = Router::new()
        .route("/health", get(health))
        .route("/metrics", get(metrics))
        .route("/plaintext", get(plaintext))
        .route("/json", get(json_endpoint))
        .route("/db-read", get(db_read))
        .route("/db-write", post(db_write))
        .route("/cpu", get(cpu))
        .route("/io", get(io))
        .with_state(state);

    let listener = tokio::net::TcpListener::bind(format!("0.0.0.0:{port}"))
        .await
        .unwrap();
    tracing::info!("rust-axum listening on :{port}");
    axum::serve(listener, app).await.unwrap();
}

async fn health() -> &'static str {
    "ok"
}

async fn metrics() -> impl IntoResponse {
    let encoder = TextEncoder::new();
    let metric_families = REGISTRY.gather();
    let mut buffer = Vec::new();
    encoder.encode(&metric_families, &mut buffer).unwrap();
    (
        [(axum::http::header::CONTENT_TYPE, "text/plain; version=0.0.4")],
        buffer,
    )
}

async fn plaintext() -> &'static str {
    HTTP_REQUESTS.with_label_values(&["/plaintext", "GET"]).inc();
    "Hello World"
}

async fn json_endpoint() -> Json<JsonPayload> {
    HTTP_REQUESTS.with_label_values(&["/json", "GET"]).inc();
    Json(JsonPayload {
        id: 1,
        name: "Benchmark".into(),
        active: true,
        roles: vec!["admin".into(), "user".into()],
    })
}

async fn db_read(State(state): State<Arc<AppState>>, Query(q): Query<DbReadQuery>) -> Result<Json<serde_json::Value>, StatusCode> {
    HTTP_REQUESTS.with_label_values(&["/db-read", "GET"]).inc();
    let op = q.op_type.unwrap_or_else(|| "simple".into());

    match op.as_str() {
        "paginated" => {
            let page = q.page.unwrap_or(1).max(1);
            let limit = q.limit.unwrap_or(20).clamp(1, 100);
            let offset = (page - 1) * limit;
            let rows: Vec<(i32, String, bool)> = sqlx::query_as(
                "SELECT id, name, active FROM benchmark_users ORDER BY id LIMIT $1 OFFSET $2",
            )
            .bind(limit)
            .bind(offset)
            .fetch_all(&state.db)
            .await
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let users: Vec<serde_json::Value> = rows
                .into_iter()
                .map(|(id, name, active)| serde_json::json!({"id": id, "name": name, "active": active}))
                .collect();
            Ok(Json(serde_json::Value::Array(users)))
        }
        "join" => {
            let rows: Vec<(i32, String, bool, Option<Vec<String>>)> = sqlx::query_as(
                r#"
                SELECT u.id, u.name, u.active, array_agg(r.role_name) AS roles
                FROM benchmark_users u
                LEFT JOIN benchmark_roles r ON r.user_id = u.id
                GROUP BY u.id, u.name, u.active
                ORDER BY u.id
                LIMIT 50
                "#,
            )
            .fetch_all(&state.db)
            .await
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let result: Vec<serde_json::Value> = rows
                .into_iter()
                .map(|(id, name, active, roles)| {
                    serde_json::json!({"id": id, "name": name, "active": active, "roles": roles.unwrap_or_default()})
                })
                .collect();
            Ok(Json(serde_json::Value::Array(result)))
        }
        _ => {
            let row: (i32, String, bool) = sqlx::query_as(
                "SELECT id, name, active FROM benchmark_users WHERE id = 1",
            )
            .fetch_one(&state.db)
            .await
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"id": row.0, "name": row.1, "active": row.2})))
        }
    }
}

async fn db_write(
    State(state): State<Arc<AppState>>,
    body: Option<Json<WriteRequest>>,
) -> Result<Json<serde_json::Value>, StatusCode> {
    HTTP_REQUESTS.with_label_values(&["/db-write", "POST"]).inc();
    let req = body.map(|b| b.0).unwrap_or(WriteRequest {
        operation: Some("insert".into()),
        count: Some(1),
    });
    let operation = req.operation.unwrap_or_else(|| "insert".into());
    let count = req.count.unwrap_or(1).clamp(1, 1000);
    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_nanos();

    match operation.as_str() {
        "update" => {
            let result = sqlx::query("UPDATE benchmark_users SET name = $1 WHERE id = 1")
                .bind(format!("Benchmark-{ts}"))
                .execute(&state.db)
                .await
                .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"operation": "update", "rows": result.rows_affected()})))
        }
        "bulk" => {
            let mut tx = state.db.begin().await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            for i in 0..count {
                sqlx::query("INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2)")
                    .bind(format!("bulk-{i}"))
                    .bind("bulk insert")
                    .execute(&mut *tx)
                    .await
                    .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            }
            tx.commit().await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"operation": "bulk", "inserted": count})))
        }
        _ => {
            let id: i32 = sqlx::query_scalar(
                "INSERT INTO benchmark_items (user_id, title, body) VALUES (1, $1, $2) RETURNING id",
            )
            .bind(format!("item-{ts}"))
            .bind("single insert")
            .fetch_one(&state.db)
            .await
            .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"operation": "insert", "id": id})))
        }
    }
}

async fn cpu(Query(q): Query<CpuQuery>) -> Result<Json<serde_json::Value>, StatusCode> {
    HTTP_REQUESTS.with_label_values(&["/cpu", "GET"]).inc();
    let op = q.op_type.unwrap_or_else(|| "sha256".into());

    match op.as_str() {
        "gzip" => {
            let data = vec![b'b'; 4096 * 7];
            let mut encoder = GzEncoder::new(Vec::new(), Compression::default());
            encoder.write_all(&data).map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let compressed = encoder.finish().map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"compressed_bytes": compressed.len()})))
        }
        "math" => {
            let mut sum = 0.0_f64;
            for i in 1..=100_000 {
                let x = i as f64;
                sum += x.sqrt() * x.sin();
            }
            Ok(Json(serde_json::json!({"result": sum})))
        }
        "fibonacci" => {
            let n = q.n.unwrap_or(35).min(45) as u32;
            Ok(Json(serde_json::json!({"fibonacci": fib(n)})))
        }
        "image" => {
            let mut buffer = vec![0u8; 128 * 128 * 4];
            for y in 0..128 {
                for x in 0..128 {
                    let idx = (128 * y + x) * 4;
                    buffer[idx] = (x * 2) as u8;
                    buffer[idx + 1] = (y * 2) as u8;
                    buffer[idx + 2] = 128;
                    buffer[idx + 3] = 255;
                }
            }
            Ok(Json(serde_json::json!({"png_bytes": buffer.len()})))
        }
        _ => {
            let data = vec![b'b'; 4096];
            let hash = Sha256::digest(data);
            Ok(Json(serde_json::json!({"sha256": hex::encode(hash)})))
        }
    }
}

async fn io(State(state): State<Arc<AppState>>, Query(q): Query<IoQuery>) -> Result<Json<serde_json::Value>, StatusCode> {
    HTTP_REQUESTS.with_label_values(&["/io", "GET"]).inc();
    let op = q.op_type.unwrap_or_else(|| "redis".into());

    match op.as_str() {
        "file" => {
            let path = "/tmp/benchmark-io.txt";
            let content = match tokio::fs::read(path).await {
                Ok(c) => c,
                Err(_) => {
                    let data = b"benchmark-file-content".to_vec();
                    let _ = tokio::fs::write(path, &data).await;
                    data
                }
            };
            Ok(Json(serde_json::json!({"bytes": content.len()})))
        }
        "http" => {
            let url = format!("http://127.0.0.1:{}/health", state.port);
            let client = reqwest::Client::builder()
                .timeout(Duration::from_secs(2))
                .build()
                .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let resp = client.get(&url).send().await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"status": resp.status().as_u16()})))
        }
        "websocket" => Ok(Json(serde_json::json!({"websocket": "supported via upgrade"}))),
        _ => {
            let mut conn = state
                .redis
                .get_multiplexed_async_connection()
                .await
                .map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let key = format!("benchmark:{ts}", ts = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos());
            conn.set_ex::<_, _, ()>(&key, "value", 30).await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            let val: String = conn.get(&key).await.map_err(|_| StatusCode::INTERNAL_SERVER_ERROR)?;
            Ok(Json(serde_json::json!({"redis_key": key, "value": val})))
        }
    }
}

fn fib(n: u32) -> u32 {
    match n {
        0 => 0,
        1 => 1,
        _ => fib(n - 1) + fib(n - 2),
    }
}

mod hex {
    pub fn encode(bytes: impl AsRef<[u8]>) -> String {
        bytes.as_ref().iter().map(|b| format!("{b:02x}")).collect()
    }
}

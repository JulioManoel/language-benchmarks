package com.benchmark.service;

import com.benchmark.dto.JsonPayload;
import com.benchmark.dto.WriteRequest;
import org.springframework.r2dbc.core.DatabaseClient;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.io.ByteArrayOutputStream;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.util.HashMap;
import java.util.Map;
import java.util.zip.GZIPOutputStream;

@Service
public class BenchmarkService {

    private final DatabaseClient databaseClient;
    private final RedisService redisService;
    private final HttpClientService httpClientService;

    public BenchmarkService(
            DatabaseClient databaseClient,
            RedisService redisService,
            HttpClientService httpClientService
    ) {
        this.databaseClient = databaseClient;
        this.redisService = redisService;
        this.httpClientService = httpClientService;
    }

    public Mono<JsonPayload> jsonPayload() {
        return Mono.just(JsonPayload.standard());
    }

    public Mono<?> dbRead(String type, int page, int limit) {
        return switch (type) {
            case "paginated" -> {
                int offset = (Math.max(page, 1) - 1) * Math.clamp(limit, 1, 100);
                int pageLimit = Math.clamp(limit, 1, 100);
                yield databaseClient
                        .sql("SELECT id, name, active FROM benchmark_users ORDER BY id LIMIT :limit OFFSET :offset")
                        .bind("limit", pageLimit)
                        .bind("offset", offset)
                        .map((row, meta) -> {
                            Map<String, Object> user = new HashMap<>();
                            user.put("id", row.get("id", Integer.class));
                            user.put("name", row.get("name", String.class));
                            user.put("active", row.get("active", Boolean.class));
                            return user;
                        })
                        .all()
                        .collectList();
            }
            case "join" -> databaseClient
                    .sql("""
                            SELECT u.id, u.name, u.active, array_agg(r.role_name) AS roles
                            FROM benchmark_users u
                            LEFT JOIN benchmark_roles r ON r.user_id = u.id
                            GROUP BY u.id, u.name, u.active
                            ORDER BY u.id
                            LIMIT 50
                            """)
                    .map((row, meta) -> {
                        Map<String, Object> item = new HashMap<>();
                        item.put("id", row.get("id", Integer.class));
                        item.put("name", row.get("name", String.class));
                        item.put("active", row.get("active", Boolean.class));
                        item.put("roles", row.get("roles", Object.class));
                        return item;
                    })
                    .all()
                    .collectList();
            default -> databaseClient
                    .sql("SELECT id, name, active FROM benchmark_users WHERE id = 1")
                    .map((row, meta) -> {
                        Map<String, Object> user = new HashMap<>();
                        user.put("id", row.get("id", Integer.class));
                        user.put("name", row.get("name", String.class));
                        user.put("active", row.get("active", Boolean.class));
                        return user;
                    })
                    .one();
        };
    }

    public Mono<Map<String, Object>> dbWrite(WriteRequest request) {
        String operation = request.operation() != null ? request.operation() : "insert";
        int count = request.count() != null ? Math.clamp(request.count(), 1, 1000) : 1;
        long ts = System.nanoTime();

        return switch (operation) {
            case "update" -> databaseClient
                    .sql("UPDATE benchmark_users SET name = :name WHERE id = 1")
                    .bind("name", "Benchmark-" + ts)
                    .fetch()
                    .rowsUpdated()
                    .map(rows -> Map.of("operation", "update", "rows", rows));
            case "bulk" -> Flux.range(0, count)
                    .flatMap(i -> databaseClient
                            .sql("INSERT INTO benchmark_items (user_id, title, body) VALUES (1, :title, :body)")
                            .bind("title", "bulk-" + i)
                            .bind("body", "bulk insert")
                            .fetch()
                            .rowsUpdated())
                    .then(Mono.just(Map.of("operation", "bulk", "inserted", count)));
            default -> databaseClient
                    .sql("INSERT INTO benchmark_items (user_id, title, body) VALUES (1, :title, :body) RETURNING id")
                    .bind("title", "item-" + ts)
                    .bind("body", "single insert")
                    .map((row, meta) -> row.get("id", Integer.class))
                    .one()
                    .map(id -> Map.of("operation", "insert", "id", id));
        };
    }

    public Mono<Map<String, Object>> cpu(String type, int n) {
        return Mono.fromCallable(() -> switch (type) {
            case "gzip" -> {
                try {
                    byte[] data = "benchmark".repeat(4096).getBytes(StandardCharsets.UTF_8);
                    ByteArrayOutputStream baos = new ByteArrayOutputStream();
                    try (GZIPOutputStream gzip = new GZIPOutputStream(baos)) {
                        gzip.write(data);
                    }
                    yield Map.<String, Object>of("compressed_bytes", baos.size());
                } catch (Exception e) {
                    throw new IllegalStateException("gzip compression failed", e);
                }
            }
            case "math" -> {
                double sum = 0;
                for (int i = 1; i <= 100_000; i++) {
                    sum += Math.sqrt(i) * Math.sin(i);
                }
                yield Map.of("result", sum);
            }
            case "fibonacci" -> Map.of("fibonacci", fib(Math.min(n, 45)));
            case "image" -> {
                byte[] buffer = new byte[128 * 128 * 4];
                for (int y = 0; y < 128; y++) {
                    for (int x = 0; x < 128; x++) {
                        int idx = (128 * y + x) * 4;
                        buffer[idx] = (byte) (x * 2);
                        buffer[idx + 1] = (byte) (y * 2);
                        buffer[idx + 2] = (byte) 128;
                        buffer[idx + 3] = (byte) 255;
                    }
                }
                yield Map.of("png_bytes", buffer.length);
            }
            default -> {
                try {
                    MessageDigest digest = MessageDigest.getInstance("SHA-256");
                    byte[] hash = digest.digest("benchmark-payload".repeat(256).getBytes(StandardCharsets.UTF_8));
                    StringBuilder hex = new StringBuilder();
                    for (byte b : hash) {
                        hex.append(String.format("%02x", b));
                    }
                    yield Map.of("sha256", hex.toString());
                } catch (Exception e) {
                    throw new IllegalStateException("SHA-256 not available", e);
                }
            }
        });
    }

    public Mono<Map<String, Object>> io(String type) {
        return switch (type) {
            case "file" -> Mono.fromCallable(() -> {
                try {
                    var path = java.nio.file.Path.of("/tmp/benchmark-io.txt");
                    if (!java.nio.file.Files.exists(path)) {
                        java.nio.file.Files.writeString(path, "benchmark-file-content");
                    }
                    byte[] content = java.nio.file.Files.readAllBytes(path);
                    return Map.<String, Object>of("bytes", content.length);
                } catch (Exception e) {
                    throw new IllegalStateException("file read failed", e);
                }
            });
            case "http" -> httpClientService.healthStatus().map(status -> Map.of("status", status));
            case "websocket" -> Mono.just(Map.of("websocket", "supported via upgrade"));
            default -> redisService.roundTrip();
        };
    }

    private int fib(int n) {
        if (n <= 1) return n;
        return fib(n - 1) + fib(n - 2);
    }
}

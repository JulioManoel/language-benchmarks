package com.benchmark.web;

import com.benchmark.dto.JsonPayload;
import com.benchmark.dto.WriteRequest;
import com.benchmark.service.BenchmarkService;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.*;
import reactor.core.publisher.Mono;

import java.util.Map;

@RestController
public class BenchmarkController {

    private final BenchmarkService benchmarkService;

    public BenchmarkController(BenchmarkService benchmarkService) {
        this.benchmarkService = benchmarkService;
    }

    @GetMapping("/health")
    public Mono<String> health() {
        return Mono.just("ok");
    }

    @GetMapping(value = "/plaintext", produces = MediaType.TEXT_PLAIN_VALUE)
    public Mono<String> plaintext() {
        return Mono.just("Hello World");
    }

    @GetMapping("/json")
    public Mono<JsonPayload> json() {
        return benchmarkService.jsonPayload();
    }

    @GetMapping("/db-read")
    public Mono<?> dbRead(
            @RequestParam(name = "type", defaultValue = "simple") String type,
            @RequestParam(defaultValue = "1") int page,
            @RequestParam(defaultValue = "20") int limit
    ) {
        return benchmarkService.dbRead(type, page, limit);
    }

    @PostMapping("/db-write")
    public Mono<Map<String, Object>> dbWrite(@RequestBody(required = false) WriteRequest request) {
        WriteRequest req = request != null ? request : new WriteRequest("insert", 1);
        return benchmarkService.dbWrite(req);
    }

    @GetMapping("/cpu")
    public Mono<Map<String, Object>> cpu(
            @RequestParam(name = "type", defaultValue = "sha256") String type,
            @RequestParam(defaultValue = "35") int n
    ) {
        return benchmarkService.cpu(type, n);
    }

    @GetMapping("/io")
    public Mono<Map<String, Object>> io(@RequestParam(name = "type", defaultValue = "redis") String type) {
        return benchmarkService.io(type);
    }
}

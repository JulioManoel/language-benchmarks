package com.benchmark.dto;

import java.util.List;

public record JsonPayload(int id, String name, boolean active, List<String> roles) {
    public static JsonPayload standard() {
        return new JsonPayload(1, "Benchmark", true, List.of("admin", "user"));
    }
}

package com.benchmark.service;

import org.springframework.data.redis.core.ReactiveStringRedisTemplate;
import org.springframework.stereotype.Service;
import reactor.core.publisher.Mono;

import java.time.Duration;
import java.util.Map;

@Service
public class RedisService {

    private final ReactiveStringRedisTemplate redisTemplate;

    public RedisService(ReactiveStringRedisTemplate redisTemplate) {
        this.redisTemplate = redisTemplate;
    }

    public Mono<Map<String, Object>> roundTrip() {
        String key = "benchmark:" + System.nanoTime();
        return redisTemplate.opsForValue()
                .set(key, "value", Duration.ofSeconds(30))
                .then(redisTemplate.opsForValue().get(key))
                .map(value -> Map.of("redis_key", key, "value", value));
    }
}

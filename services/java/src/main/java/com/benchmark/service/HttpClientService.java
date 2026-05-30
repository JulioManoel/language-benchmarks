package com.benchmark.service;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

@Service
public class HttpClientService {

    private final WebClient webClient;

    public HttpClientService(@Value("${server.port:8080}") int port) {
        this.webClient = WebClient.builder()
                .baseUrl("http://127.0.0.1:" + port)
                .build();
    }

    public Mono<Integer> healthStatus() {
        return webClient.get()
                .uri("/health")
                .exchangeToMono(response -> Mono.just(response.statusCode().value()));
    }
}

package com.example.teamforge.auth.service;

import com.example.teamforge.auth.config.LoginRateLimitProperties;
import lombok.RequiredArgsConstructor;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayDeque;
import java.util.Deque;
import java.util.HashMap;
import java.util.Map;

/** 인증 결과와 관계없이 IP별 최근 요청 수를 제한한다. */
@RequiredArgsConstructor
public class LoginRateLimiter {
    private final LoginRateLimitProperties properties;
    private final Clock clock;
    private final Map<String, Deque<Instant>> clients = new HashMap<>();

    public synchronized Decision acquire(String client) {
        Instant now = clock.instant();
        Deque<Instant> requests = clients.get(client);
        if (requests == null) {
            if (clients.size() >= properties.maxClients()) {
                clients.values().removeIf(history -> { expire(history, now); return history.isEmpty(); });
                // 활성 이력을 퇴출해 기존 IP의 한도가 초기화되지 않도록 한다.
                if (clients.size() >= properties.maxClients()) {
                    return new Decision(false, secondsUntil(now, now.plus(properties.window())));
                }
            }
            requests = new ArrayDeque<>();
            clients.put(client, requests);
        }
        expire(requests, now);
        if (requests.size() >= properties.maxRequests()) {
            return new Decision(false, secondsUntil(now, requests.getFirst().plus(properties.window())));
        }
        requests.addLast(now);
        return new Decision(true, 0);
    }

    private void expire(Deque<Instant> requests, Instant now) {
        Instant cutoff = now.minus(properties.window());
        while (!requests.isEmpty() && !requests.getFirst().isAfter(cutoff)) requests.removeFirst();
    }

    private long secondsUntil(Instant now, Instant until) {
        return Math.max(1, (Duration.between(now, until).toMillis() + 999) / 1000);
    }

    public record Decision(boolean allowed, long retryAfterSeconds) { }

}

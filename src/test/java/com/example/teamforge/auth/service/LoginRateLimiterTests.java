package com.example.teamforge.auth.service;

import com.example.teamforge.auth.config.LoginRateLimitProperties;
import org.junit.jupiter.api.Test;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.*;

class LoginRateLimiterTests {
    @Test
    void allowsTenRequestsThenRejectsUntilTheFirstRequestExpires() {
        // given
        MutableClock clock = new MutableClock();
        LoginRateLimiter limiter = limiter(clock, 100);
        for (int index = 0; index < 10; index++) assertTrue(limiter.acquire("client").allowed());

        // when / then
        assertEquals(new LoginRateLimiter.Decision(false, 60), limiter.acquire("client"));
        clock.advance(Duration.ofMillis(1100));
        assertEquals(59, limiter.acquire("client").retryAfterSeconds());
        assertTrue(limiter.acquire("another-client").allowed());
        clock.advance(Duration.ofMillis(58900));
        assertTrue(limiter.acquire("client").allowed());
    }

    @Test
    void expiresOnlyOldRequestsInsteadOfResettingTheEntireCounter() {
        // given
        MutableClock clock = new MutableClock();
        LoginRateLimiter limiter = limiter(clock, 100);
        for (int index = 0; index < 5; index++) assertTrue(limiter.acquire("client").allowed());
        clock.advance(Duration.ofSeconds(30));
        for (int index = 0; index < 5; index++) assertTrue(limiter.acquire("client").allowed());

        // when / then: 최근 60초 안의 요청 수를 유지한다.
        clock.advance(Duration.ofMillis(29999));
        assertEquals(1, limiter.acquire("client").retryAfterSeconds());
        clock.advance(Duration.ofMillis(1));
        for (int index = 0; index < 5; index++) assertTrue(limiter.acquire("client").allowed());
        assertEquals(new LoginRateLimiter.Decision(false, 30), limiter.acquire("client"));
    }

    @Test
    void concurrentRequestsCannotExceedTenAdmissions() throws Exception {
        // given
        LoginRateLimiter limiter = limiter(new MutableClock(), 100);
        ExecutorService executor = Executors.newFixedThreadPool(10);
        try {
            List<Future<LoginRateLimiter.Decision>> requests = new ArrayList<>();

            // when
            for (int index = 0; index < 30; index++) requests.add(executor.submit(() -> limiter.acquire("client")));
            int admitted = 0;
            for (Future<LoginRateLimiter.Decision> request : requests) {
                if (request.get(5, TimeUnit.SECONDS).allowed()) admitted++;
            }

            // then
            assertEquals(10, admitted);
            assertEquals(new LoginRateLimiter.Decision(false, 60), limiter.acquire("client"));
        } finally {
            executor.shutdownNow();
        }
    }

    @Test
    void rejectedRequestsDoNotExtendTheWaitingPeriod() {
        // given
        MutableClock clock = new MutableClock();
        LoginRateLimiter limiter = limiter(clock, 100);
        for (int index = 0; index < 10; index++) assertTrue(limiter.acquire("client").allowed());

        // when / then
        clock.advance(Duration.ofSeconds(59));
        for (int index = 0; index < 20; index++) assertFalse(limiter.acquire("client").allowed());
        clock.advance(Duration.ofSeconds(1));
        assertTrue(limiter.acquire("client").allowed());
    }

    @Test
    void fullClientTablePreservesActiveLimitsAndRecoversAfterExpiry() {
        // given
        MutableClock clock = new MutableClock();
        LoginRateLimiter limiter = limiter(clock, 1);
        for (int index = 0; index < 10; index++) assertTrue(limiter.acquire("client").allowed());

        // when / then: 새 주소 때문에 기존 IP의 한도가 초기화되지 않는다.
        assertFalse(limiter.acquire("new-client").allowed());
        assertFalse(limiter.acquire("client").allowed());
        clock.advance(Duration.ofMinutes(1));
        assertTrue(limiter.acquire("new-client").allowed());
    }

    private LoginRateLimiter limiter(Clock clock, int maxClients) {
        return new LoginRateLimiter(new LoginRateLimitProperties(10, Duration.ofMinutes(1), maxClients, List.of()), clock);
    }

    private static class MutableClock extends Clock {
        private Instant now = Instant.parse("2026-01-01T00:00:00Z");
        void advance(Duration duration) { now = now.plus(duration); }
        @Override public ZoneId getZone() { return ZoneOffset.UTC; }
        @Override public Clock withZone(ZoneId zone) { return Clock.fixed(now, zone); }
        @Override public Instant instant() { return now; }
    }
}

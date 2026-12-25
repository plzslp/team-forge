package com.example.teamforge.auth.config;

import jakarta.validation.constraints.Max;
import jakarta.validation.constraints.Min;
import jakarta.validation.constraints.NotNull;
import jakarta.validation.constraints.Size;
import org.springframework.boot.context.properties.ConfigurationProperties;
import org.springframework.boot.context.properties.bind.DefaultValue;
import org.springframework.validation.annotation.Validated;

import java.time.Duration;
import java.util.List;

@Validated
@ConfigurationProperties("teamforge.auth.rate-limit")
public record LoginRateLimitProperties(
        @DefaultValue("10") @Min(1) @Max(100) int maxRequests,
        @DefaultValue("1m") @NotNull Duration window,
        @DefaultValue("10000") @Min(1) @Max(100000) int maxClients,
        @DefaultValue({"127.0.0.1/32", "::1/128"}) @NotNull @Size(max = 32) List<String> trustedProxies) {
    public LoginRateLimitProperties {
        if (window != null && (window.compareTo(Duration.ofSeconds(1)) < 0 || window.compareTo(Duration.ofDays(1)) > 0)) {
            throw new IllegalArgumentException("로그인 제한 시간은 1초 이상 1일 이하여야 합니다.");
        }
    }
}

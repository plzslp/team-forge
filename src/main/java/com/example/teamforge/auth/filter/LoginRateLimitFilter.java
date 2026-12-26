package com.example.teamforge.auth.filter;

import com.example.teamforge.auth.service.LoginClientIpResolver;
import com.example.teamforge.auth.service.LoginRateLimiter;
import com.example.teamforge.common.exception.ErrorCode;
import com.example.teamforge.common.exception.ErrorResponse;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import lombok.RequiredArgsConstructor;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpMethod;
import org.springframework.http.MediaType;
import org.springframework.security.web.servlet.util.matcher.PathPatternRequestMatcher;
import org.springframework.security.web.util.matcher.RequestMatcher;
import org.springframework.web.filter.OncePerRequestFilter;
import tools.jackson.databind.json.JsonMapper;

import java.io.IOException;
import java.nio.charset.StandardCharsets;

@RequiredArgsConstructor
public class LoginRateLimitFilter extends OncePerRequestFilter {
    private static final RequestMatcher LOGIN = PathPatternRequestMatcher.withDefaults().matcher(HttpMethod.POST, "/login");
    private final LoginRateLimiter limiter;
    private final LoginClientIpResolver clientIpResolver;
    private final JsonMapper jsonMapper;

    @Override
    protected boolean shouldNotFilter(HttpServletRequest request) {
        return !LOGIN.matches(request);
    }

    @Override
    protected void doFilterInternal(HttpServletRequest request, HttpServletResponse response, FilterChain chain)
            throws ServletException, IOException {
        String client = clientIpResolver.resolve(request);
        LoginRateLimiter.Decision decision = limiter.acquire(client);
        if (!decision.allowed()) {
            response.setStatus(ErrorCode.LOGIN_RATE_LIMITED.getStatus().value());
            response.setHeader(HttpHeaders.RETRY_AFTER, Long.toString(decision.retryAfterSeconds()));
            response.setHeader(HttpHeaders.CACHE_CONTROL, "no-store");
            response.setContentType(MediaType.APPLICATION_JSON_VALUE);
            response.setCharacterEncoding(StandardCharsets.UTF_8.name());
            jsonMapper.writeValue(response.getWriter(), ErrorResponse.from(ErrorCode.LOGIN_RATE_LIMITED));
            return;
        }
        chain.doFilter(request, response);
    }
}

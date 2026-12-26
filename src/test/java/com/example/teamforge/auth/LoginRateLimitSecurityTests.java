package com.example.teamforge.auth;

import jakarta.servlet.http.Cookie;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.MvcResult;
import org.springframework.test.web.servlet.ResultActions;
import org.springframework.test.web.servlet.request.MockHttpServletRequestBuilder;

import java.util.regex.Matcher;
import java.util.regex.Pattern;

import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.security.test.web.servlet.response.SecurityMockMvcResultMatchers.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.*;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.*;

@SpringBootTest(properties = {
        "spring.datasource.url=jdbc:h2:mem:login-rate-limit-security;DB_CLOSE_DELAY=-1",
        "teamforge.auth.rate-limit.max-requests=10",
        "teamforge.auth.rate-limit.window=1m",
        "teamforge.auth.rate-limit.trusted-proxies=172.18.0.1/32"
})
@AutoConfigureMockMvc
class LoginRateLimitSecurityTests {
    @Autowired MockMvc mvc;

    @Test
    void blocksBeforeAuthenticationWithJsonRetryAfterAndNoRedirect() throws Exception {
        // given
        for (int index = 0; index < 10; index++) {
            login("203.0.113.1", null, "test-user", "wrong").andExpect(redirectedUrl("/login?error"));
        }

        // when / then: 정답 비밀번호여도 제한된 IP에서는 인증을 실행하지 않는다.
        MvcResult blocked = login("203.0.113.1", null, "test-user", "password")
                .andExpect(status().isTooManyRequests()).andExpect(unauthenticated())
                .andExpect(header().doesNotExist("Location"))
                .andExpect(header().string("Cache-Control", "no-store"))
                .andExpect(jsonPath("$.code").value("LOGIN_RATE_LIMITED"))
                .andExpect(jsonPath("$.message").isString()).andReturn();
        long seconds = Long.parseLong(blocked.getResponse().getHeader("Retry-After"));
        assertTrue(seconds >= 1 && seconds <= 60);
        mvc.perform(get("/login").with(request -> { request.setRemoteAddr("203.0.113.1"); return request; }))
                .andExpect(status().isOk());
        mvc.perform(get("/")).andExpect(status().isOk());
    }

    @Test
    void spoofingForwardedHeadersCannotResetAnUntrustedPeersBudget() throws Exception {
        // given
        for (int index = 0; index < 10; index++) {
            login("203.0.113.2", "198.51.100." + (index + 1), "test-user", "wrong").andExpect(status().isFound());
        }

        // when / then
        login("203.0.113.2", "198.51.100.3", "test-user", "wrong").andExpect(status().isTooManyRequests());
        login("203.0.113.3", null, "test-user", "password").andExpect(authenticated());
    }

    @Test
    void trustedProxyKeepsDifferentClientsIndependent() throws Exception {
        // given
        for (int index = 0; index < 10; index++) {
            login("172.18.0.1", "203.0.113.4", "test-user", "wrong").andExpect(status().isFound());
        }

        // when / then
        login("172.18.0.1", "203.0.113.4", "test-user", "password").andExpect(status().isTooManyRequests());
        login("172.18.0.1", "203.0.113.5", "test-user", "password").andExpect(authenticated());
    }

    @Test
    void successfulAndFailedLoginsShareTheSameRequestBudget() throws Exception {
        // given
        for (int index = 0; index < 10; index++) {
            String password = index % 2 == 0 ? "password" : "wrong";
            ResultActions result = login("203.0.113.6", null, "test-user", password);
            if (index % 2 == 0) result.andExpect(redirectedUrl("/swagger-ui.html")).andExpect(authenticated());
            else result.andExpect(redirectedUrl("/login?error")).andExpect(unauthenticated());
        }

        // when / then
        login("203.0.113.6", null, "test-user", "password").andExpect(status().isTooManyRequests());
    }

    @Test
    void csrfValidationRemainsEnabledAndRejectedPostsAlsoCount() throws Exception {
        // when / then
        for (int index = 0; index < 10; index++) {
            mvc.perform(post("/login").param("username", "test-user").param("password", "wrong")
                    .with(request -> { request.setRemoteAddr("203.0.113.7"); return request; }))
                    .andExpect(status().isForbidden());
        }
        login("203.0.113.7", null, "test-user", "password").andExpect(status().isTooManyRequests());
    }

    private ResultActions login(String peer, String forwarded, String username, String password) throws Exception {
        MvcResult form = mvc.perform(get("/login")).andExpect(status().isOk()).andReturn();
        Cookie cookie = form.getResponse().getCookie("XSRF-TOKEN");
        assertNotNull(cookie);
        Matcher field = Pattern.compile("name=\"_csrf\"[^>]*value=\"([^\"]+)\"")
                .matcher(form.getResponse().getContentAsString());
        assertTrue(field.find());
        MockHttpServletRequestBuilder request = post("/login").cookie(cookie).param("_csrf", field.group(1))
                .param("username", username).param("password", password)
                .with(value -> { value.setRemoteAddr(peer); return value; });
        if (forwarded != null) request.header("X-Forwarded-For", forwarded);
        return mvc.perform(request);
    }
}

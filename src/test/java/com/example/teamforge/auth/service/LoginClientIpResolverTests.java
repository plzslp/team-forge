package com.example.teamforge.auth.service;

import com.example.teamforge.auth.config.LoginRateLimitProperties;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.web.MockHttpServletRequest;

import java.time.Duration;
import java.util.List;

import static org.junit.jupiter.api.Assertions.assertEquals;

class LoginClientIpResolverTests {
    private final LoginClientIpResolver resolver = new LoginClientIpResolver(
            new LoginRateLimitProperties(5, Duration.ofMinutes(5), 100, List.of("127.0.0.1/32", "::1/128", "172.18.0.1/32")));

    @Test
    void ignoresSpoofedHeadersFromUntrustedPeers() {
        // given
        MockHttpServletRequest request = request("203.0.113.10", "198.51.100.1");
        request.addHeader("Forwarded", "for=198.51.100.2");
        request.addHeader("X-Real-IP", "198.51.100.3");

        // when / then
        assertEquals("203.0.113.10", resolver.resolve(request));
    }

    @Test
    void takesFirstUntrustedAddressFromTheRightOfTheTrustedChain() {
        // given
        MockHttpServletRequest request = request("172.18.0.1", "198.51.100.99, 203.0.113.10, 127.0.0.1");

        // when / then: 왼쪽의 임의 헤더 값으로 실제 클라이언트 주소를 바꾸지 않는다.
        assertEquals("203.0.113.10", resolver.resolve(request));
    }

    @Test
    void combinesMultipleForwardedForHeadersInWireOrder() {
        // given
        MockHttpServletRequest request = request("172.18.0.1", "198.51.100.99");
        request.addHeader("X-Forwarded-For", "203.0.113.10, 127.0.0.1");

        // when / then
        assertEquals("203.0.113.10", resolver.resolve(request));
    }

    @Test
    void normalizesEquivalentIpv6AndMappedIpv4Representations() {
        // when / then
        assertEquals(resolver.resolve(request("127.0.0.1", "2001:db8::1")),
                resolver.resolve(request("127.0.0.1", "2001:0db8:0:0:0:0:0:1")));
        assertEquals("198.51.100.7", resolver.resolve(request("::1", "::ffff:198.51.100.7")));
    }

    @ParameterizedTest
    @ValueSource(strings = {"example.com", "999.1.1.1", "1.2.3.4:8080", "[::1]", "fe80::1%eth0", "", "1.2.3.4,"})
    void malformedAddressesFallBackToThePeerWithoutDnsLookup(String header) {
        // when / then
        assertEquals("172.18.0.1", resolver.resolve(request("172.18.0.1", header)));
    }

    @Test
    void boundsForwardedHeaderLengthAndHopCount() {
        // when / then
        assertEquals("172.18.0.1", resolver.resolve(request("172.18.0.1", "1".repeat(1025))));
        assertEquals("172.18.0.1", resolver.resolve(request("172.18.0.1", "127.0.0.1,".repeat(16) + "203.0.113.10")));
        assertEquals("172.18.0.1", resolver.resolve(request("172.18.0.1", null)));
    }

    private MockHttpServletRequest request(String peer, String forwarded) {
        MockHttpServletRequest request = new MockHttpServletRequest();
        request.setRemoteAddr(peer);
        if (forwarded != null) request.addHeader("X-Forwarded-For", forwarded);
        return request;
    }
}

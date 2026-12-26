package com.example.teamforge.auth.service;

import com.example.teamforge.auth.config.LoginRateLimitProperties;
import jakarta.servlet.http.HttpServletRequest;
import org.springframework.security.web.util.matcher.IpAddressMatcher;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;

/** 전송 계층의 직접 연결 주소가 신뢰 목록에 있을 때만 X-Forwarded-For를 해석한다. */
public class LoginClientIpResolver {
    private final List<IpAddressMatcher> trustedProxies;

    public LoginClientIpResolver(LoginRateLimitProperties properties) {
        trustedProxies = properties.trustedProxies().stream().map(IpAddressMatcher::new).toList();
    }

    public String resolve(HttpServletRequest request) {
        String peer = normalize(request.getRemoteAddr());
        if (peer == null) return "unknown";
        if (!trusted(peer)) return peer;
        Enumeration<String> headers = request.getHeaders("X-Forwarded-For");
        List<String> chain = new ArrayList<>();
        int length = 0;
        while (headers.hasMoreElements()) {
            String header = headers.nextElement();
            length += header.length();
            if (length > 1024) return peer;
            for (String part : header.split(",", -1)) {
                String address = normalize(part.trim());
                if (address == null || chain.size() >= 16) return peer;
                chain.add(address);
            }
        }
        String client = peer;
        for (int index = chain.size() - 1; index >= 0 && trusted(client); index--) client = chain.get(index);
        return client;
    }

    private boolean trusted(String address) {
        return trustedProxies.stream().anyMatch(proxy -> proxy.matches(address));
    }

    private String normalize(String address) {
        if (address == null || address.isEmpty() || address.length() > 45) return null;
        if (address.contains(":")) {
            if (!address.matches("[0-9a-fA-F:.]+")) return null;
        } else {
            if (!address.matches("[0-9]{1,3}(\\.[0-9]{1,3}){3}")) return null;
            String[] octets = address.split("\\.");
            for (String octet : octets) if (Integer.parseInt(octet) > 255) return null;
        }
        try {
            // 위에서 숫자 IP 리터럴로 제한했으므로 호스트 이름의 DNS 조회는 하지 않는다.
            return InetAddress.getByName(address).getHostAddress();
        } catch (UnknownHostException exception) {
            return null;
        }
    }
}

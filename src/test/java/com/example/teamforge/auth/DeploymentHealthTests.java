package com.example.teamforge.auth;

import com.zaxxer.hikari.HikariDataSource;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.annotation.DirtiesContext;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "spring.datasource.url=jdbc:h2:mem:deployment-health-test;DB_CLOSE_DELAY=-1",
        "management.server.address=127.0.0.1",
        "management.server.port=0",
        "management.endpoints.web.exposure.include=health",
        "management.endpoint.health.probes.enabled=true",
        "management.endpoint.health.show-details=never",
        "management.endpoint.health.group.readiness.include=readinessState,db"
})
@DirtiesContext
class DeploymentHealthTests {
    @Autowired HikariDataSource dataSource;
    @Value("${local.management.port}") int managementPort;
    @Value("${local.server.port}") int applicationPort;

    @Test
    void readinessChecksDatabaseWithoutExposingDetailsOrApplicationEndpoint() throws Exception {
        // given
        HttpClient client = HttpClient.newHttpClient();

        // when / then: 내부 관리 포트에서만 익명 readiness 조회를 허용한다.
        HttpResponse<String> ready = get(client, managementPort, "/actuator/health/readiness");
        assertEquals(200, ready.statusCode());
        assertFalse(ready.body().contains("components"));
        assertEquals(404, get(client, applicationPort, "/actuator/health/readiness").statusCode());
        assertEquals(302, get(client, managementPort, "/actuator/health").statusCode());

        // when / then: DB 연결 실패를 정상 기동으로 판단하지 않는다.
        dataSource.close();
        assertEquals(503, get(client, managementPort, "/actuator/health/readiness").statusCode());
    }

    private HttpResponse<String> get(HttpClient client, int port, String path) throws Exception {
        return client.send(HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path)).GET().build(),
                HttpResponse.BodyHandlers.ofString());
    }
}

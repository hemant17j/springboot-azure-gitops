package com.example.demoapp;

import java.net.InetAddress;
import java.net.UnknownHostException;
import java.time.Instant;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.health.actuate.endpoint.HealthEndpoint;
import org.springframework.boot.health.contributor.Status;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@RestController
@RequestMapping("/api")
public class ApiController {

    // JSON shapes returned by the endpoints. Records keep the fields in this order.
    record HealthResponse(String status, String service, String version, Instant timestamp) {
    }

    record InfoResponse(String service, String version, String environment, String hostname, Instant startedAt) {
    }

    private final HealthEndpoint healthEndpoint;
    private final String service;
    private final String version;
    private final String environment;
    private final Instant startedAt = Instant.now();

    public ApiController(HealthEndpoint healthEndpoint,
                         @Value("${spring.application.name}") String service,
                         @Value("${app.version}") String version,
                         @Value("${app.environment}") String environment) {
        this.healthEndpoint = healthEndpoint;
        this.service = service;
        this.version = version;
        this.environment = environment;
    }

    // Reuses Spring Boot's own health check, so /api/health and the Kubernetes probes always agree.
    // Returns 200 when the app is UP, otherwise 503 so load balancers stop sending traffic.
    @GetMapping("/health")
    public ResponseEntity<HealthResponse> health() {
        Status status = healthEndpoint.health().getStatus();
        HttpStatus httpStatus = Status.UP.equals(status) ? HttpStatus.OK : HttpStatus.SERVICE_UNAVAILABLE;
        return ResponseEntity.status(httpStatus)
            .body(new HealthResponse(status.getCode(), service, version, Instant.now()));
    }

    @GetMapping("/info")
    public InfoResponse info() {
        return new InfoResponse(service, version, environment, hostname(), startedAt);
    }

    // In Kubernetes the hostname is the pod name, so you can see which replica answered.
    private static String hostname() {
        try {
            return InetAddress.getLocalHost().getHostName();
        } catch (UnknownHostException e) {
            return "unknown";
        }
    }
}
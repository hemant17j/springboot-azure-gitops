package com.example.demoapp;

import org.junit.jupiter.api.Test;

import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.availability.AvailabilityChangeEvent;
import org.springframework.boot.availability.ReadinessState;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc;
import org.springframework.context.ApplicationContext;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.web.servlet.MockMvc;

import static org.hamcrest.Matchers.containsString;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.content;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.forwardedUrl;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

// Starts the whole application in memory (no real port), so tests never clash with a running app.
@SpringBootTest
@AutoConfigureMockMvc
class DemoAppApplicationTests {

    @Autowired
    private MockMvc mvc;

    @Test
    void homepageIsServed() throws Exception {
        mvc.perform(get("/")).andExpect(forwardedUrl("index.html"));
        mvc.perform(get("/index.html"))
            .andExpect(status().isOk())
            .andExpect(content().string(containsString("<title>demo-app</title>")));
    }

    @Test
    void apiHealthIsUp() throws Exception {
        mvc.perform(get("/api/health"))
            .andExpect(status().isOk())
            .andExpect(jsonPath("$.status").value("UP"))
            .andExpect(jsonPath("$.service").value("demo-app"))
            .andExpect(jsonPath("$.version").value("local"))
            .andExpect(jsonPath("$.timestamp").isNotEmpty());
    }

    @Test
    @DirtiesContext // this test changes the app's state, so give the next tests a fresh app
    void apiHealthReturns503WhenAppIsNotReady(@Autowired ApplicationContext context) throws Exception {
        AvailabilityChangeEvent.publish(context, ReadinessState.REFUSING_TRAFFIC);

        mvc.perform(get("/api/health"))
            .andExpect(status().isServiceUnavailable())
            .andExpect(jsonPath("$.status").value("OUT_OF_SERVICE"));
    }

    @Test
    void apiInfoReturnsAppDetails() throws Exception {
        mvc.perform(get("/api/info"))
            .andExpect(status().isOk())
            .andExpect(jsonPath("$.service").value("demo-app"))
            .andExpect(jsonPath("$.version").value("local"))
            .andExpect(jsonPath("$.environment").value("local"))
            .andExpect(jsonPath("$.hostname").isNotEmpty())
            .andExpect(jsonPath("$.startedAt").isNotEmpty());
    }

    @Test
    void kubernetesProbesAreUp() throws Exception {
        mvc.perform(get("/actuator/health/liveness")).andExpect(status().isOk());
        mvc.perform(get("/actuator/health/readiness")).andExpect(status().isOk());
    }

    @Test
    void otherActuatorEndpointsAreHidden() throws Exception {
        mvc.perform(get("/actuator/env")).andExpect(status().isNotFound());
    }
}
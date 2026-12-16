/*
 * Copyright 2026 Google LLC
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package anthos.samples.bankofanthos.transactionhistory;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;

import com.google.cloud.spring.autoconfigure.core.GcpProperties;
import java.io.IOException;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.AnnotationConfigApplicationContext;
import org.springframework.context.annotation.Configuration;
import org.springframework.core.env.MapPropertySource;
import org.springframework.core.env.MutablePropertySources;
import org.springframework.core.env.StandardEnvironment;
import org.springframework.core.io.support.ResourcePropertySource;

/**
 * Tests for project ID resolution logic in TransactionHistoryApplication.
 * Verifies fix for issue #2309: GOOGLE_CLOUD_PROJECT env var should
 * take precedence over the GCE metadata server project.
 */
class TransactionHistoryApplicationTest {

    @Test
    @DisplayName("When GOOGLE_CLOUD_PROJECT is set, use it without querying metadata")
    void resolveProjectIdPrefersEnvVar() {
        AtomicBoolean metadataQueried = new AtomicBoolean(false);
        String result = TransactionHistoryApplication.resolveProjectId(
                "project-b", () -> {
                    metadataQueried.set(true);
                    return "project-a";
                });
        assertEquals("project-b", result);
        assertFalse(metadataQueried.get());
    }

    @Test
    @DisplayName("When GOOGLE_CLOUD_PROJECT is null, fall back to metadata")
    void resolveProjectIdFallsBackToMetadata() {
        String result = TransactionHistoryApplication.resolveProjectId(
                null, () -> "project-a");
        assertEquals("project-a", result);
    }

    @Test
    @DisplayName("When GOOGLE_CLOUD_PROJECT is empty, fall back to metadata")
    void resolveProjectIdFallsBackToMetadataWhenEmpty() {
        String result = TransactionHistoryApplication.resolveProjectId(
                "", () -> "project-a");
        assertEquals("project-a", result);
    }

    @Test
    @DisplayName("When both are null, return empty string")
    void resolveProjectIdReturnsEmptyWhenBothNull() {
        assertEquals("", TransactionHistoryApplication.resolveProjectId(
                null, () -> null));
        assertEquals("", TransactionHistoryApplication.resolveProjectId(
                null, null));
    }

    @Test
    @DisplayName("When env var is set and metadata is null, use env var")
    void resolveProjectIdUsesEnvVarWhenMetadataNull() {
        String result = TransactionHistoryApplication.resolveProjectId(
                "project-b", () -> null);
        assertEquals("project-b", result);
    }

    @Test
    @DisplayName("When GOOGLE_CLOUD_PROJECT is unset, spring.cloud.gcp.project-id resolves to null")
    void gcpPropertiesProjectIdIsNullWhenEnvVarUnset() throws IOException {
        GcpProperties gcpProperties = bindGcpProperties(
                Map.of("PORT", "8080", "ENABLE_TRACING", "false"));
        assertNull(gcpProperties.getProjectId());
    }

    @Test
    @DisplayName("When spring.cloud.gcp.project-id is set, GcpProperties binds to it")
    void gcpPropertiesProjectIdUsesExplicitPropertyWhenSet() throws IOException {
        GcpProperties gcpProperties = bindGcpProperties(
                Map.of("PORT", "8080", "ENABLE_TRACING", "false",
                        "spring.cloud.gcp.project-id", "project-c"));
        assertEquals("project-c", gcpProperties.getProjectId());
    }

    private static GcpProperties bindGcpProperties(Map<String, Object> envOverrides)
            throws IOException {
        StandardEnvironment env = new StandardEnvironment();
        MutablePropertySources sources = env.getPropertySources();
        sources.remove(StandardEnvironment.SYSTEM_ENVIRONMENT_PROPERTY_SOURCE_NAME);
        sources.remove(StandardEnvironment.SYSTEM_PROPERTIES_PROPERTY_SOURCE_NAME);
        sources.addFirst(new MapPropertySource("testEnv", envOverrides));
        sources.addLast(new ResourcePropertySource("classpath:application.properties"));

        try (AnnotationConfigApplicationContext ctx =
                new AnnotationConfigApplicationContext()) {
            ctx.setEnvironment(env);
            ctx.register(GcpPropertiesTestConfig.class);
            ctx.refresh();
            return ctx.getBean(GcpProperties.class);
        }
    }

    @Configuration
    @EnableConfigurationProperties(GcpProperties.class)
    static class GcpPropertiesTestConfig {
    }
}

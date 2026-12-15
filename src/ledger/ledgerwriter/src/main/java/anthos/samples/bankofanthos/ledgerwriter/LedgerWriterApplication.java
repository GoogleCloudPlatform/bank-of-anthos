/*
 * Copyright 2020 Google LLC
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package anthos.samples.bankofanthos.ledgerwriter;

import com.google.cloud.MetadataConfig;
import com.google.cloud.spring.autoconfigure.core.GcpProperties;
import com.google.cloud.spring.core.GcpProjectIdProvider;
import io.micrometer.stackdriver.StackdriverConfig;
import io.micrometer.stackdriver.StackdriverMeterRegistry;
import java.util.HashMap;
import java.util.Map;
import javax.annotation.PreDestroy;
import org.apache.logging.log4j.Level;
import org.apache.logging.log4j.LogManager;
import org.apache.logging.log4j.Logger;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.actuate.autoconfigure.tracing.zipkin.ZipkinAutoConfiguration;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.EnableConfigurationProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.web.client.RestTemplate;

/**
 * Entry point for the LedgerWriter Spring Boot application.
 *
 * Microservice to accept new transactions for the bank ledger.
 */
@SpringBootApplication(exclude = ZipkinAutoConfiguration.class)
@EnableConfigurationProperties(GcpProperties.class)
public class LedgerWriterApplication {

    private static final Logger LOGGER = LogManager.getLogger(LedgerWriterApplication.class);

    private static final String[] EXPECTED_ENV_VARS = {
            "VERSION",
            "PORT",
            "LOCAL_ROUTING_NUM",
            "BALANCES_API_ADDR",
            "PUB_KEY_PATH",
            "SPRING_DATASOURCE_URL",
            "SPRING_DATASOURCE_USERNAME",
            "SPRING_DATASOURCE_PASSWORD"
    };

    public static void main(String[] args) {
        // Check that all required environment variables are set.
        for (String v : EXPECTED_ENV_VARS) {
            String value = System.getenv(v);
            if (value == null) {
                LOGGER.fatal(String.format(
                        "%s environment variable not set", v));
                System.exit(1);
            }
        }
        SpringApplication.run(LedgerWriterApplication.class, args);
        LOGGER.log(Level.forName("STARTUP", Level.FATAL.intLevel()),
                String.format("Started LedgerWriter service. Log level is: %s",
                        LOGGER.getLevel().toString()));
    }

    @Bean
    public RestTemplate restTemplate() {
        return new RestTemplate();
    }

    @PreDestroy
    public void destroy() {
        LOGGER.info("LedgerWriter service shutting down");
    }

    /**
     * Initializes Meter Registry with custom Stackdriver configuration
     *
     * @return the StackdriverMeterRegistry with configuration
     */
    @Bean
    public static StackdriverMeterRegistry stackdriver() {

        return StackdriverMeterRegistry.builder(new StackdriverConfig() {
            @Override
            public boolean enabled() {
                boolean enableMetricsExport = true;

                if (System.getenv("ENABLE_METRICS") != null
                        && System.getenv("ENABLE_METRICS").equals("false")) {
                    enableMetricsExport = false;
                }

                LOGGER.info(String.format("Enable metrics export: %b",
                        enableMetricsExport));
                return enableMetricsExport;
            }

            @Override
            public String projectId() {
                return resolveProjectId(
                        System.getenv("GOOGLE_CLOUD_PROJECT"),
                        MetadataConfig.getProjectId());
            }

            @Override
            public String get(String key) {
                return null;
            }

            @Override
            public String resourceType() {
                return "k8s_container";
            }

            @Override
            public Map<String, String> resourceLabels() {
                Map<String, String> map = new HashMap<>();
                String podName = System.getenv("HOSTNAME");
                String containerName = podName.substring(0,
                        podName.indexOf("-"));
                map.put("location", MetadataConfig.getZone());
                map.put("container_name", containerName);
                map.put("pod_name", podName);
                map.put("cluster_name", MetadataConfig.getClusterName());
                map.put("namespace_name", System.getenv("NAMESPACE"));
                return map;
            }
        }).build();
    }

    /**
     * Provides the GCP project ID for Spring Cloud GCP (e.g. Cloud Trace).
     * Respects an explicit {@code spring.cloud.gcp.project-id} property first,
     * then {@code GOOGLE_CLOUD_PROJECT}, and falls back to the GCE metadata
     * server when unset or empty.
     *
     * @param gcpProperties Spring Cloud GCP properties
     * @return the {@link GcpProjectIdProvider}
     */
    @Bean
    public static GcpProjectIdProvider gcpProjectIdProvider(
            GcpProperties gcpProperties) {
        return () -> resolveGcpProjectId(
                gcpProperties.getProjectId(),
                System.getenv("GOOGLE_CLOUD_PROJECT"),
                MetadataConfig.getProjectId());
    }

    static String resolveGcpProjectId(String configuredProjectId,
            String envProjectId, String metadataProjectId) {
        if (configuredProjectId != null && !configuredProjectId.isEmpty()) {
            return configuredProjectId;
        }
        return resolveProjectId(envProjectId, metadataProjectId);
    }

    /**
     * Resolves the GCP project ID for metrics export.
     * Prefers the GOOGLE_CLOUD_PROJECT env var over the GCE metadata server
     * to support cross-project Workload Identity setups (issue #2309).
     *
     * @param envProjectId      value of GOOGLE_CLOUD_PROJECT env var (may be null)
     * @param metadataProjectId value from GCE metadata server (may be null)
     * @return resolved project ID, or empty string if both are null
     */
    static String resolveProjectId(String envProjectId,
            String metadataProjectId) {
        if (envProjectId != null && !envProjectId.isEmpty()) {
            return envProjectId;
        }
        if (metadataProjectId != null) {
            return metadataProjectId;
        }
        return "";
    }
}

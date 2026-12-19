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

import java.util.concurrent.atomic.AtomicBoolean;
import org.junit.jupiter.api.DisplayName;
import org.junit.jupiter.api.Test;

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
    @DisplayName("When GOOGLE_CLOUD_PROJECT is null or blank, fall back to metadata")
    void resolveProjectIdFallsBackToMetadata() {
        assertEquals("project-a", TransactionHistoryApplication.resolveProjectId(null, () -> "project-a"));
        assertEquals("project-a", TransactionHistoryApplication.resolveProjectId("", () -> "project-a"));
        assertEquals("project-a", TransactionHistoryApplication.resolveProjectId("   ", () -> "project-a"));
    }

    @Test
    @DisplayName("When both env var and metadata are unavailable, return empty string")
    void resolveProjectIdReturnsEmptyWhenUnavailable() {
        assertEquals("", TransactionHistoryApplication.resolveProjectId(null, () -> null));
        assertEquals("", TransactionHistoryApplication.resolveProjectId(null, null));
    }

    @Test
    @DisplayName("When env var is set and metadata is null, use trimmed env var")
    void resolveProjectIdUsesEnvVarWhenMetadataNull() {
        assertEquals("project-b", TransactionHistoryApplication.resolveProjectId(" project-b ", () -> null));
    }
}

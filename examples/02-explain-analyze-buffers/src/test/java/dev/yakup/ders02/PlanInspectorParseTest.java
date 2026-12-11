package dev.yakup.ders02;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

/** Veritabanı gerektirmeyen birim testi: JSON plan ayrıştırma. (Ders makinesinde alınmış gerçek çıktı.) */
class PlanInspectorParseTest {

    private static final String NESTED_LOOP_JSON = """
            [{"Plan": {"Node Type": "Nested Loop", "Plan Rows": 1, "Actual Rows": 50000, "Actual Loops": 1,
                       "Shared Hit Blocks": 149560, "Shared Read Blocks": 1197, "Temp Written Blocks": 0,
                       "Plans": [
                         {"Node Type": "Index Scan", "Relation Name": "orders", "Index Name": "orders_status_idx",
                          "Plan Rows": 1, "Actual Rows": 50000, "Actual Loops": 1,
                          "Shared Hit Blocks": 757, "Shared Read Blocks": 0, "Temp Written Blocks": 0},
                         {"Node Type": "Index Scan", "Relation Name": "customers", "Index Name": "customers_pkey",
                          "Plan Rows": 1, "Actual Rows": 1, "Actual Loops": 50000,
                          "Shared Hit Blocks": 148803, "Shared Read Blocks": 1197, "Temp Written Blocks": 0}]},
              "Planning Time": 0.349, "Execution Time": 155.468}]
            """;

    @Test
    void parsesTreeAndFindsWorstEstimate() {
        PlanInspector inspector = new PlanInspector(null, null, new ObjectMapper());

        PlanReport report = inspector.parse(NESTED_LOOP_JSON);

        assertThat(report.nodes()).hasSize(3);
        assertThat(report.totalSharedBlocks()).isEqualTo(150_757);
        assertThat(report.executionTimeMs()).isEqualTo(155.468);
        assertThat(report.hasSeqScanOn("orders")).isFalse();
        // İç Index Scan 50.000 kez döndü ama her döngüde 1 satır: tahmin aslında doğru
        assertThat(report.nodes().get(2).estimateErrorFactor()).isEqualTo(1.0);
        assertThat(report.worstEstimate().estimateErrorFactor()).isEqualTo(50_000.0);
    }
}

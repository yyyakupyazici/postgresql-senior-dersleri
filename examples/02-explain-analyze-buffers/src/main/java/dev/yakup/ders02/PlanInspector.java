package dev.yakup.ders02;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.ArrayList;
import java.util.List;

/**
 * Bir sorguyu EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ile çalıştırır ve planı özetler.
 *
 * <p>ÖNEMLİ: EXPLAIN ANALYZE sorguyu gerçekten çalıştırır. DML'in kalıcı olmaması için
 * her çağrı ayrı bir transaction'da yapılır ve sonunda HER ZAMAN rollback edilir.
 *
 * <p>Bu sınıf test/teşhis amaçlıdır; prod trafiğinde her istekte çağırma
 * (prod için auto_explain kullan — Ders 10).
 */
@Component
public class PlanInspector {

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final ObjectMapper mapper;

    public PlanInspector(JdbcTemplate jdbc, TransactionTemplate tx, ObjectMapper mapper) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.mapper = mapper;
    }

    public PlanReport analyze(String sql, Object... params) {
        String json = tx.execute(status -> {
            status.setRollbackOnly();               // DML dahil hiçbir etki kalıcı olmasın
            return jdbc.queryForObject("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql, String.class, params);
        });
        return parse(json);
    }

    PlanReport parse(String json) {
        try {
            JsonNode top = mapper.readTree(json).get(0);
            List<PlanNode> nodes = new ArrayList<>();
            collect(top.get("Plan"), nodes);
            return new PlanReport(nodes,
                    top.path("Planning Time").asDouble(),
                    top.path("Execution Time").asDouble(),
                    json);
        } catch (Exception e) {
            throw new IllegalStateException("EXPLAIN çıktısı okunamadı: " + json, e);
        }
    }

    private void collect(JsonNode plan, List<PlanNode> out) {
        out.add(new PlanNode(
                plan.path("Node Type").asText(),
                plan.path("Relation Name").asText(null),
                plan.path("Index Name").asText(null),
                plan.path("Plan Rows").asDouble(),
                plan.path("Actual Rows").asDouble(),
                plan.path("Actual Loops").asLong(),
                plan.path("Shared Hit Blocks").asLong(),
                plan.path("Shared Read Blocks").asLong(),
                plan.path("Temp Written Blocks").asLong()));
        for (JsonNode child : plan.path("Plans")) {
            collect(child, out);
        }
    }
}

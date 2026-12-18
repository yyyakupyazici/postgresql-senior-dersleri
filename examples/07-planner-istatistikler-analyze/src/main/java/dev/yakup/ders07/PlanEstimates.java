package dev.yakup.ders07;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.ArrayList;
import java.util.List;

/**
 * Plandaki her düğüm için tahmin/gerçek oranını (q-error) çıkarır. Test ve teşhis içindir:
 * EXPLAIN ANALYZE sorguyu gerçekten çalıştırır, o yüzden transaction her zaman geri alınır.
 */
@Component
public class PlanEstimates {

    public record NodeEstimate(String node, String relation, double estimated, double actual) {

        /** 1 = kusursuz; 100 = 100 kat az VEYA fazla tahmin. */
        public double error() {
            double e = Math.max(estimated, 1);
            double a = Math.max(actual, 1);
            return Math.max(e / a, a / e);
        }
    }

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final ObjectMapper mapper;

    public PlanEstimates(JdbcTemplate jdbc, TransactionTemplate tx, ObjectMapper mapper) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.mapper = mapper;
    }

    /** LIMIT altındaki düğümler yarıda kesildiği için orada yüksek oran hata sayılmaz; onları yorumlarken dikkat. */
    public List<NodeEstimate> of(String sql, Object... params) {
        String json = tx.execute(status -> {
            status.setRollbackOnly();
            return jdbc.queryForObject("EXPLAIN (ANALYZE, TIMING OFF, FORMAT JSON) " + sql, String.class, params);
        });
        try {
            List<NodeEstimate> nodes = new ArrayList<>();
            collect(mapper.readTree(json).get(0).get("Plan"), nodes);
            return nodes;
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("EXPLAIN çıktısı okunamadı", e);
        }
    }

    private static void collect(JsonNode plan, List<NodeEstimate> out) {
        // Plan Rows ve Actual Rows ikisi de loop BAŞINA değerdir, çarpmadan karşılaştırılır.
        out.add(new NodeEstimate(plan.path("Node Type").asText(), plan.path("Relation Name").asText(""),
                plan.path("Plan Rows").asDouble(), plan.path("Actual Rows").asDouble()));
        plan.path("Plans").forEach(child -> collect(child, out));
    }
}

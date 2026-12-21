package dev.yakup.ders08;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.ArrayList;
import java.util.List;

/** Join algoritmasını ve diske taşmayı testte görünür kılar. Sorguyu gerçekten çalıştırır, sonra geri alır. */
@Component
public class PlanShape {

    /** tempBlocks: 8 KB'lık geçici blok (okunan + yazılan). maxHashBatches: 1'den büyükse hash join diske taşmıştır. */
    public record Shape(List<String> nodes, long tempBlocks, int maxHashBatches) {
        public boolean spilled() {
            return tempBlocks > 0;
        }
    }

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final ObjectMapper mapper;
    private final WorkMem workMem;

    public PlanShape(JdbcTemplate jdbc, TransactionTemplate tx, ObjectMapper mapper, WorkMem workMem) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.mapper = mapper;
        this.workMem = workMem;
    }

    public Shape of(int workMemMb, String sql, Object... params) {
        String json = tx.execute(status -> {
            status.setRollbackOnly();
            workMem.raiseForCurrentTransaction(workMemMb);
            jdbc.execute("SET LOCAL max_parallel_workers_per_gather = 0");
            return jdbc.queryForObject("EXPLAIN (ANALYZE, BUFFERS, TIMING OFF, FORMAT JSON) " + sql, String.class, params);
        });
        try {
            JsonNode root = mapper.readTree(json).get(0).get("Plan");
            List<String> nodes = new ArrayList<>();
            int batches = collect(root, nodes);
            // BUFFERS sayaçları üst düğümde toplanmış gelir; alt düğümleri ayrıca toplamak çift sayar.
            long temp = root.path("Temp Read Blocks").asLong() + root.path("Temp Written Blocks").asLong();
            return new Shape(nodes, temp, batches);
        } catch (JsonProcessingException e) {
            throw new IllegalStateException("EXPLAIN çıktısı okunamadı", e);
        }
    }

    private static int collect(JsonNode plan, List<String> nodes) {
        String type = plan.path("Node Type").asText();
        String join = plan.path("Join Type").asText("");
        nodes.add(join.isEmpty() || join.equals("Inner") ? type : type + " " + join);
        int batches = plan.path("Hash Batches").asInt(0);
        for (JsonNode child : plan.path("Plans")) {
            batches = Math.max(batches, collect(child, nodes));
        }
        return batches;
    }
}

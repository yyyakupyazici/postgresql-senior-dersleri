package dev.yakup.ders03;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.ArrayList;
import java.util.List;

/**
 * Sorguyu (Hibernate'ın ürettiği SQL dahil, ? parametreleriyle) EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON)
 * ile çalıştırır. Her çağrı rollback edilen bir transaction'dadır. Sadece test/teşhis içindir.
 */
@Component
public class PlanInspector {

    public record Node(String type, String index, long heapFetches, long sharedHit, long sharedRead) {
    }

    public record Plan(List<Node> nodes, long totalBuffers) {

        public boolean has(String nodeType) {
            return nodes.stream().anyMatch(n -> n.type().equals(nodeType));
        }

        public boolean uses(String nodeType, String index) {
            return nodes.stream().anyMatch(n -> n.type().equals(nodeType) && index.equals(n.index()));
        }

        public long heapFetches() {
            return nodes.stream().mapToLong(Node::heapFetches).sum();
        }

        public List<String> types() {
            return nodes.stream().map(Node::type).toList();
        }
    }

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final ObjectMapper mapper;

    public PlanInspector(JdbcTemplate jdbc, TransactionTemplate tx, ObjectMapper mapper) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.mapper = mapper;
    }

    public Plan analyze(String sql, Object... params) {
        String json = tx.execute(status -> {
            status.setRollbackOnly();
            return jdbc.queryForObject("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + sql, String.class, params);
        });
        try {
            JsonNode root = mapper.readTree(json).get(0).get("Plan");
            List<Node> nodes = new ArrayList<>();
            collect(root, nodes);
            long total = root.path("Shared Hit Blocks").asLong() + root.path("Shared Read Blocks").asLong();
            return new Plan(nodes, total);
        } catch (Exception e) {
            throw new IllegalStateException("EXPLAIN çıktısı okunamadı: " + json, e);
        }
    }

    private void collect(JsonNode plan, List<Node> out) {
        out.add(new Node(plan.path("Node Type").asText(), plan.path("Index Name").asText(null),
                plan.path("Heap Fetches").asLong(), plan.path("Shared Hit Blocks").asLong(),
                plan.path("Shared Read Blocks").asLong()));
        for (JsonNode child : plan.path("Plans")) {
            collect(child, out);
        }
    }
}

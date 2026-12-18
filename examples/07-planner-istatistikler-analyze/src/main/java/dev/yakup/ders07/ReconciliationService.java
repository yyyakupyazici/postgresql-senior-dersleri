package dev.yakup.ders07;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.List;

@Service
public class ReconciliationService {

    static final String MATCH_SQL = """
            SELECT count(*)
            FROM payments p
            JOIN bank_lines b ON b.import_id = p.import_id AND b.ref = p.ref AND b.amount = p.amount
            WHERE p.import_id = ?
            """;

    public record Line(String ref, BigDecimal amount) {
    }

    private final JdbcTemplate jdbc;
    private final TableStatistics statistics;

    public ReconciliationService(JdbcTemplate jdbc, TableStatistics statistics) {
        this.jdbc = jdbc;
        this.statistics = statistics;
    }

    /**
     * Toplu yükleme ve ANALYZE aynı transaction'da: commit'ten sonra "veri var, istatistik yok" penceresi kalmaz.
     * ANALYZE en sonda, çünkü aldığı ShareUpdateExclusiveLock commit'e kadar sürer. Okuma/yazmayı engellemez,
     * ama aynı tabloyu yükleyen ikinci bir import'un ANALYZE'ı bekler. Dakikada onlarca küçük import varsa bunu yapma.
     */
    @Transactional
    public void importLines(int importId, List<Line> payments, List<Line> bankLines) {
        insert("INSERT INTO payments (import_id, ref, amount) VALUES (?, ?, ?)", importId, payments);
        insert("INSERT INTO bank_lines (import_id, ref, amount) VALUES (?, ?, ?)", importId, bankLines);
        statistics.analyze("payments");
        statistics.analyze("bank_lines");
    }

    public long countMatched(int importId) {
        Long count = jdbc.queryForObject(MATCH_SQL, Long.class, importId);
        return count == null ? 0 : count;
    }

    private void insert(String sql, int importId, List<Line> lines) {
        jdbc.batchUpdate(sql, lines, 1000, (ps, line) -> {
            ps.setInt(1, importId);
            ps.setString(2, line.ref());
            ps.setBigDecimal(3, line.amount());
        });
    }
}

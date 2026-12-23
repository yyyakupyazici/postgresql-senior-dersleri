package dev.yakup.ders10;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Repository;

import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

/**
 * pg_stat_statements okuyucusu. Sadece bu veritabanının sorguları, queryid başına toplanmış.
 *
 * Prod notu: view'ı okumak için pg_read_all_stats rolü yeterli (superuser gerekmez);
 * bu rol olmadan başka kullanıcıların sorgu metinleri "<insufficient privilege>" görünür.
 */
@Repository
public class QueryStatsRepository {

    private static final String SNAPSHOT_SQL = """
            SELECT queryid,
                   min(query)                             AS query,
                   sum(calls)                             AS calls,
                   sum(total_exec_time)                   AS total_exec_time,
                   sum(rows)                              AS rows,
                   sum(shared_blks_hit + shared_blks_read) AS shared_blks,
                   sum(temp_blks_written)                 AS temp_blks_written
            FROM pg_stat_statements
            WHERE dbid = (SELECT oid FROM pg_database WHERE datname = current_database())
              AND queryid IS NOT NULL
            GROUP BY queryid
            """;

    private static final RowMapper<QueryStat> MAPPER = (rs, i) -> new QueryStat(
            rs.getLong("queryid"),
            rs.getString("query"),
            rs.getLong("calls"),
            rs.getDouble("total_exec_time"),
            rs.getLong("rows"),
            rs.getLong("shared_blks"),
            rs.getLong("temp_blks_written"));

    private final JdbcTemplate jdbc;

    public QueryStatsRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** Sunucunun zamanını en çok yiyen sorgular (kümülatif, son reset'ten beri). */
    public List<QueryStat> topByTotalTime(int limit) {
        return jdbc.query(SNAPSHOT_SQL + " ORDER BY sum(total_exec_time) DESC LIMIT ?", MAPPER, limit);
    }

    /** queryid -> sayaçlar. İki snapshot'ın farkı "bu aralıkta ne oldu"yu verir; reset gerekmez. */
    public Map<Long, QueryStat> snapshot() {
        Map<Long, QueryStat> result = new LinkedHashMap<>();
        for (QueryStat stat : jdbc.query(SNAPSHOT_SQL, MAPPER)) {
            result.put(stat.queryId(), stat);
        }
        return result;
    }
}

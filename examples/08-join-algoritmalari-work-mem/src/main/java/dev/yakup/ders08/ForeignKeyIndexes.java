package dev.yakup.ders08;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.util.List;

/** Index'i olmayan foreign key'ler: join'de seq scan ve ebeveyn silmede yavaşlık adayı. */
@Component
public class ForeignKeyIndexes {

    private final JdbcTemplate jdbc;

    public ForeignKeyIndexes(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<String> missing() {
        return jdbc.query("""
                SELECT c.conrelid::regclass || '.' || c.conname
                FROM pg_constraint c
                WHERE c.contype = 'f'
                  AND NOT EXISTS (SELECT 1 FROM pg_index i
                                  WHERE i.indrelid = c.conrelid AND i.indisvalid AND i.indpred IS NULL
                                    AND (i.indkey::int2[])[0:cardinality(c.conkey) - 1] @> c.conkey)
                ORDER BY 1
                """, (rs, n) -> rs.getString(1));
    }
}

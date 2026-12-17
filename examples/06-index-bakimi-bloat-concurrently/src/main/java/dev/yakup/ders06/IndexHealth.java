package dev.yakup.ders06;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.List;

/** Sadece katalog ve istatistik view'larını okur; pgstatindex gibi index'i baştan sona tarayan çağrı yoktur. */
@Repository
public class IndexHealth {

    public record InvalidIndex(String name, boolean maintainedOnWrite, long bytes) {
    }

    public record UnusedIndex(String name, long bytes) {
    }

    public record RedundantIndex(String name, String coveredBy, long bytes) {
    }

    private final JdbcTemplate jdbc;

    public IndexHealth(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** Şu anda kurulmakta olan index'ler de INVALID görünür; onları hariç tutar. */
    public List<InvalidIndex> invalid() {
        return jdbc.query("""
                SELECT i.indexrelid::regclass::text AS name, i.indisready, pg_relation_size(i.indexrelid) AS bytes
                FROM pg_index i
                WHERE NOT i.indisvalid
                  AND NOT EXISTS (SELECT 1 FROM pg_stat_progress_create_index p WHERE p.index_relid = i.indexrelid)
                ORDER BY 1
                """, (rs, n) -> new InvalidIndex(rs.getString(1), rs.getBoolean(2), rs.getLong(3)));
    }

    /**
     * Silme ADAYI listesi, silme listesi değil: sayaçlar sunucuya özeldir (replica'ya da bak)
     * ve pg_stat_database.stats_reset'ten beri toplanır. UNIQUE ve constraint index'leri hariçtir.
     */
    public List<UnusedIndex> unusedCandidates(long minBytes) {
        return jdbc.query("""
                SELECT s.indexrelid::regclass::text AS name, pg_relation_size(s.indexrelid) AS bytes
                FROM pg_stat_user_indexes s
                JOIN pg_index i ON i.indexrelid = s.indexrelid
                WHERE s.idx_scan = 0 AND i.indisvalid AND NOT i.indisunique
                  AND NOT EXISTS (SELECT 1 FROM pg_constraint c WHERE c.conindid = s.indexrelid)
                  AND pg_relation_size(s.indexrelid) >= ?
                ORDER BY bytes DESC
                """, (rs, n) -> new UnusedIndex(rs.getString(1), rs.getLong(2)), minBytes);
    }

    /**
     * B-tree'lerde anahtarları başka bir index'in baş kısmı olan (veya birebir aynı olan) index'ler.
     * Expression, partial ve INCLUDE'lu index'leri bilerek değerlendirmez; DESC farkını yakalamaz.
     */
    public List<RedundantIndex> redundant() {
        return jdbc.query("""
                WITH ix AS (
                  SELECT i.indexrelid, i.indrelid, i.indisunique, i.indnatts, i.indnkeyatts,
                         (SELECT array_agg(concat_ws(':', a, o, f, coll) ORDER BY n)
                          FROM unnest(i.indkey::int2[], i.indclass::oid[], i.indoption::int2[], i.indcollation::oid[])
                               WITH ORDINALITY u(a, o, f, coll, n)
                          WHERE n <= i.indnkeyatts) AS keys
                  FROM pg_index i
                  JOIN pg_class c ON c.oid = i.indexrelid
                  JOIN pg_am am ON am.oid = c.relam
                  JOIN pg_namespace ns ON ns.oid = c.relnamespace
                  WHERE am.amname = 'btree' AND i.indexprs IS NULL AND i.indpred IS NULL AND i.indisvalid
                    AND ns.nspname NOT IN ('pg_catalog', 'pg_toast', 'information_schema'))
                SELECT DISTINCT ON (a.indexrelid) a.indexrelid::regclass::text, b.indexrelid::regclass::text,
                       pg_relation_size(a.indexrelid)
                FROM ix a
                JOIN ix b ON a.indrelid = b.indrelid AND a.indexrelid <> b.indexrelid
                         AND b.keys[1:cardinality(a.keys)] = a.keys
                WHERE NOT a.indisunique AND a.indnatts = a.indnkeyatts
                  AND (cardinality(b.keys) > cardinality(a.keys) OR b.indisunique OR b.indexrelid < a.indexrelid)
                ORDER BY a.indexrelid, pg_relation_size(b.indexrelid)
                """, (rs, n) -> new RedundantIndex(rs.getString(1), rs.getString(2), rs.getLong(3)));
    }
}

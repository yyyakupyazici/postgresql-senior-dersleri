package dev.yakup.ders10;

import java.util.Comparator;
import java.util.List;
import java.util.Map;
import java.util.Optional;

/**
 * İki pg_stat_statements snapshot'ı arasındaki fark.
 * Prod'da: her 5-15 dakikada snapshot al (ya da pg_stat_monitor / Prometheus postgres_exporter),
 * grafikleri farktan çiz. "Son reset'ten beri ortalama" deploy sonrası gerilemeyi saklar.
 */
public final class QueryStatsDelta {

    private final List<QueryStat> changed;

    private QueryStatsDelta(List<QueryStat> changed) {
        this.changed = changed;
    }

    public static QueryStatsDelta between(Map<Long, QueryStat> before, Map<Long, QueryStat> after) {
        List<QueryStat> changed = after.values().stream()
                .map(now -> now.minus(before.get(now.queryId())))
                .filter(d -> d.calls() > 0)
                .sorted(Comparator.comparingDouble(QueryStat::totalExecMs).reversed())
                .toList();
        return new QueryStatsDelta(changed);
    }

    public List<QueryStat> byTotalTime() {
        return changed;
    }

    /** Normalleştirilmiş metinde parçası geçen sorgular (örn. "FROM customers WHERE id"). */
    public List<QueryStat> matching(String fragment) {
        String needle = normalize(fragment);
        return changed.stream().filter(s -> normalize(s.query()).contains(needle)).toList();
    }

    public Optional<QueryStat> single(String fragment) {
        List<QueryStat> found = matching(fragment);
        if (found.size() > 1) {
            throw new IllegalStateException(found.size() + " sorgu eşleşti: " + fragment);
        }
        return found.stream().findFirst();
    }

    public long callsOf(String fragment) {
        return matching(fragment).stream().mapToLong(QueryStat::calls).sum();
    }

    private static String normalize(String sql) {
        return sql.replaceAll("\\s+", " ").trim().toLowerCase();
    }
}

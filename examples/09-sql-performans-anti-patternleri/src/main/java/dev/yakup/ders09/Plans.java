package dev.yakup.ders09;

import org.springframework.jdbc.core.ConnectionCallback;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.sql.ResultSet;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Sorgunun planını metin olarak döndürür; testte "index kullanıyor mu, Sort var mı" kontrolü için. */
@Component
public class Plans {

    private final JdbcTemplate jdbc;

    public Plans(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public String explain(String sql, Object... params) {
        return String.join("\n", jdbc.queryForList("EXPLAIN (COSTS OFF) " + sql, String.class, params));
    }

    /**
     * Uygulamanın prepared statement'ı belli bir süre sonra kullanabileceği GENERIC planı gösterir.
     * sql $1, $2 ... ile yazılır; paramTypes ör. "text, bigint".
     * Not: psql'deki EXPLAIN (GENERIC_PLAN) JDBC'de çalışmaz; sürücü $1'i bağlanacak parametre sanır.
     * Bu yüzden PREPARE + force_generic_plan + EXPLAIN EXECUTE kullanıyoruz (aynı bağlantıda).
     */
    public String genericPlan(String paramTypes, String sql) {
        int paramCount = paramTypes.isBlank() ? 0 : paramTypes.split(",").length;
        String nulls = String.join(", ", Collections.nCopies(paramCount, "NULL"));
        return jdbc.execute((ConnectionCallback<String>) con -> {
            try (Statement st = con.createStatement()) {
                st.execute("PREPARE ders09_plan(" + paramTypes + ") AS " + sql);
                try {
                    st.execute("SET plan_cache_mode = force_generic_plan");
                    List<String> lines = new ArrayList<>();
                    try (ResultSet rs = st.executeQuery("EXPLAIN (COSTS OFF) EXECUTE ders09_plan(" + nulls + ")")) {
                        while (rs.next()) {
                            lines.add(rs.getString(1));
                        }
                    }
                    return String.join("\n", lines);
                } finally {
                    st.execute("RESET plan_cache_mode");
                    st.execute("DEALLOCATE ders09_plan");
                }
            }
        });
    }
}

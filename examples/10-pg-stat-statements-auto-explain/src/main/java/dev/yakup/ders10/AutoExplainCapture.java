package dev.yakup.ders10;

import org.springframework.jdbc.core.ConnectionCallback;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.SQLWarning;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.List;

/**
 * Bir sorgunun auto_explain planını JDBC üzerinden, NOTICE olarak yakalar.
 *
 * Test / teşhis aracıdır, prod isteği yolunda kullanılmaz:
 *  - LOAD superuser ister (ya da kütüphane $libdir/plugins altında olmalı).
 *  - LOAD edilen kütüphane havuzdaki o bağlantıda kalır; ayarları finally'de geri alıyoruz.
 * Prod'da auto_explain shared_preload_libraries / session_preload_libraries ile yüklenir ve LOG seviyesinde sunucu log'una yazar.
 */
@Component
public class AutoExplainCapture {

    private static final List<String> SETTINGS = List.of(
            "auto_explain.log_level", "auto_explain.log_min_duration", "auto_explain.log_analyze",
            "auto_explain.log_buffers", "auto_explain.log_timing");

    private final JdbcTemplate jdbc;

    public AutoExplainCapture(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /** Sorguyu çalıştırır, satırları tüketir ve auto_explain'in ürettiği plan metin(ler)ini döner. */
    public List<String> explain(String sql, Object... args) {
        return jdbc.execute((ConnectionCallback<List<String>>) con -> {
            enable(con);
            try (PreparedStatement ps = con.prepareStatement(sql)) {
                for (int i = 0; i < args.length; i++) {
                    ps.setObject(i + 1, args[i]);
                }
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        // satırları tüket: plan ExecutorEnd'de, sorgu bitince log'lanır
                    }
                }
                List<String> plans = new ArrayList<>();
                for (SQLWarning w = ps.getWarnings(); w != null; w = w.getNextWarning()) {
                    if (w.getMessage() != null && w.getMessage().contains("plan:")) {
                        plans.add(w.getMessage());
                    }
                }
                return plans;
            } finally {
                disable(con);
            }
        });
    }

    private static void enable(Connection con) throws SQLException {
        try (Statement st = con.createStatement()) {
            st.execute("LOAD 'auto_explain'");
            st.execute("SET auto_explain.log_level = notice");
            st.execute("SET auto_explain.log_min_duration = 0");
            st.execute("SET auto_explain.log_analyze = on");
            st.execute("SET auto_explain.log_buffers = on");
            st.execute("SET auto_explain.log_timing = off");
        }
    }

    private static void disable(Connection con) throws SQLException {
        try (Statement st = con.createStatement()) {
            for (String setting : SETTINGS) {
                st.execute("RESET " + setting);
            }
        }
    }
}

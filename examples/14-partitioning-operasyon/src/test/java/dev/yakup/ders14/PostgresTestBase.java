package dev.yakup.ders14;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.postgresql.ds.PGSimpleDataSource;
import org.testcontainers.containers.PostgreSQLContainer;

import javax.sql.DataSource;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.sql.Connection;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Duration;
import java.time.YearMonth;
import java.util.ArrayList;
import java.util.List;

/**
 * Spring'siz JUnit 5 tabanı: PartitionOps düz JDBC olduğu için Spring context'e gerek yok.
 *
 * Varsayılan: Testcontainers ile postgres:17. DERS_PG_URL verilirse o veritabanı kullanılır
 * (ör. jdbc:postgresql://localhost:5445/ders14_app). Testler kendi şemasında ({@code ops_test}) çalışır,
 * Flyway'in kurduğu public.events'e dokunmaz.
 *
 * Her test temiz başlar: 2026-01 .. 2026-12 (12 aylık partition, hepsi createMonthViaAttach ile),
 * 36.500 olay (864 sn'de bir, 50 müşteri, olay tipleri sırayla).
 */
abstract class PostgresTestBase {

    static final String SCHEMA = "ops_test";
    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES = EXTERNAL_URL != null ? null
            : new PostgreSQLContainer<>("postgres:17").withCommand("postgres", "-c", "fsync=off");

    static final DataSource DS;

    static {
        PGSimpleDataSource ds = new PGSimpleDataSource();
        if (POSTGRES != null) {
            POSTGRES.start();
            ds.setURL(POSTGRES.getJdbcUrl());
            ds.setUser(POSTGRES.getUsername());
            ds.setPassword(POSTGRES.getPassword());
        } else {
            ds.setURL(EXTERNAL_URL);
            ds.setUser(System.getenv().getOrDefault("DERS_PG_USER", "postgres"));
            ds.setPassword(System.getenv().getOrDefault("DERS_PG_PASSWORD", "postgres"));
        }
        ds.setCurrentSchema(SCHEMA);
        ds.setApplicationName("ders14-test");
        DS = ds;
    }

    protected final PartitionOps ops = new PartitionOps(DS, SCHEMA, Duration.ofMillis(500));
    private final List<Connection> opened = new ArrayList<>();

    @BeforeEach
    void seed() throws Exception {
        exec("DROP SCHEMA IF EXISTS " + SCHEMA + " CASCADE");
        exec("CREATE SCHEMA " + SCHEMA);
        exec(schemaSql());                                       // Flyway V1 ile aynı DDL
        for (int m = 1; m <= 12; m++) {
            ops.createMonthViaAttach("events", YearMonth.of(2026, m));
        }
        exec("""
                INSERT INTO events (created_at, customer_id, event_type, payload)
                SELECT timestamptz '2026-01-01 00:00+00' + g * interval '864 seconds',
                       1 + g % 50, (ARRAY['login','view','order'])[1 + g % 3], 'p' || g
                FROM generate_series(0, 36499) g""");
        exec("ANALYZE events");
    }

    @AfterEach
    void closeOpened() {
        for (Connection c : opened) {
            try {
                c.close();
            } catch (SQLException ignored) {
                // test bağlantısı
            }
        }
    }

    /** Uzun süren bir rapor sorgusunu taklit eder: açık transaction, parent'ta AccessShareLock. */
    protected Connection openLongReader() throws SQLException {
        Connection c = newConnection();
        c.setAutoCommit(false);
        try (Statement st = c.createStatement()) {
            st.executeQuery("SELECT count(*) FROM events WHERE customer_id = 7").close();
        }
        return c;
    }

    protected Connection newConnection() throws SQLException {
        Connection c = DS.getConnection();
        opened.add(c);
        return c;
    }

    protected void exec(String sql) throws SQLException {
        try (Connection c = DS.getConnection(); Statement st = c.createStatement()) {
            st.execute(sql);
        }
    }

    protected long queryLong(String sql) throws SQLException {
        try (Connection c = DS.getConnection(); Statement st = c.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            return rs.getLong(1);
        }
    }

    protected List<String> queryStrings(String sql) throws SQLException {
        try (Connection c = DS.getConnection(); Statement st = c.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            List<String> out = new ArrayList<>();
            while (rs.next()) {
                out.add(rs.getString(1));
            }
            return out;
        }
    }

    protected List<String> partitionNames() throws SQLException {
        return ops.partitions("events").stream().map(PartitionOps.Partition::name).toList();
    }

    private static String schemaSql() throws IOException {
        try (InputStream in = PostgresTestBase.class.getResourceAsStream("/db/migration/V1__schema.sql")) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }
}

package dev.yakup.ders16;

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
import java.util.ArrayList;
import java.util.List;

/**
 * Spring'siz JUnit 5 tabanı. Varsayılan: Testcontainers postgres:17. DERS_PG_URL verilirse o veritabanı.
 * Testler kendi şemasında (lock_test) çalışır.
 */
abstract class PostgresTestBase {

    static final String SCHEMA = "lock_test";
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
        ds.setApplicationName("ders16-test");
        DS = ds;
    }

    private final List<Connection> opened = new ArrayList<>();

    @BeforeEach
    void seed() throws Exception {
        exec("DROP SCHEMA IF EXISTS " + SCHEMA + " CASCADE");
        exec("CREATE SCHEMA " + SCHEMA);
        exec(schemaSql());
        exec("INSERT INTO accounts (id, balance) SELECT g, 10000 FROM generate_series(1, 1000) g");
        exec("INSERT INTO customers SELECT g, 'm' || g || '@ornek.com', 'Musteri ' || g FROM generate_series(1, 1000) g");
        exec("INSERT INTO jobs (queue, payload) SELECT 'invoice', 'order-' || g FROM generate_series(1, 2000) g");
        exec("ANALYZE");
    }

    @AfterEach
    void closeOpened() {
        synchronized (opened) {
        for (Connection c : opened) {
            try {
                if (!c.getAutoCommit()) {
                    c.rollback();
                }
                c.close();
            } catch (SQLException ignored) {
                // test bağlantısı
            }
        }
        opened.clear();
        }
    }

    /** Elle yönetilen bir "oturum": autocommit kapalı, READ COMMITTED. Test sonunda rollback + close. */
    protected Connection session() throws SQLException {
        Connection c = DS.getConnection();
        synchronized (opened) {
            opened.add(c);
        }
        c.setAutoCommit(false);
        return c;
    }

    protected void exec(String sql) throws SQLException {
        try (Connection c = DS.getConnection(); Statement st = c.createStatement()) {
            st.execute(sql);
        }
    }

    protected static int update(Connection c, String sql) throws SQLException {
        try (Statement st = c.createStatement()) {
            return st.executeUpdate(sql);
        }
    }

    protected static String queryString(Connection c, String sql) throws SQLException {
        try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            return rs.getString(1);
        }
    }

    protected static long queryLong(Connection c, String sql) throws SQLException {
        try (Statement st = c.createStatement(); ResultSet rs = st.executeQuery(sql)) {
            rs.next();
            return rs.getLong(1);
        }
    }

    protected long queryLong(String sql) throws SQLException {
        try (Connection c = DS.getConnection()) {
            return queryLong(c, sql);
        }
    }

    private static String schemaSql() throws IOException {
        try (InputStream in = PostgresTestBase.class.getResourceAsStream("/db/migration/V1__schema.sql")) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }
}

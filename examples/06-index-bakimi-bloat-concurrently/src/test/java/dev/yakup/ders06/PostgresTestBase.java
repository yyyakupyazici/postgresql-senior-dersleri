package dev.yakup.ders06;

import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;

/**
 * Varsayılan: Testcontainers ile postgres:17 kaldırılır (Docker gerekir).
 * DERS_PG_URL verilirse o veritabanı kullanılır (boş, ayrı bir veritabanı ver):
 *   DERS_PG_URL=jdbc:postgresql://localhost:5432/ders06_app mvn -q verify
 */
@SpringBootTest
abstract class PostgresTestBase {

    private static final String EXTERNAL_URL = System.getenv("DERS_PG_URL");

    @SuppressWarnings("resource")
    private static final PostgreSQLContainer<?> POSTGRES =
            EXTERNAL_URL != null ? null : new PostgreSQLContainer<>("postgres:17");

    static {
        if (POSTGRES != null) {
            POSTGRES.start();
        }
    }

    @DynamicPropertySource
    static void datasource(DynamicPropertyRegistry registry) {
        if (POSTGRES != null) {
            registry.add("spring.datasource.url", POSTGRES::getJdbcUrl);
            registry.add("spring.datasource.username", POSTGRES::getUsername);
            registry.add("spring.datasource.password", POSTGRES::getPassword);
        }
    }

    @Autowired
    protected JdbcTemplate jdbc;
}

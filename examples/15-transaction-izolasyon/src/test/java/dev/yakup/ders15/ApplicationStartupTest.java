package dev.yakup.ders15;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.junit.jupiter.Container;
import org.testcontainers.junit.jupiter.Testcontainers;

import java.util.concurrent.CompletableFuture;

import static org.assertj.core.api.Assertions.assertThat;

/** Spring kablolaması: @Transactional(SERIALIZABLE) proxy'si + dış retry facade'i. */
@SpringBootTest
@Testcontainers
class ApplicationStartupTest {

    @Container
    static final PostgreSQLContainer<?> PG = new PostgreSQLContainer<>("postgres:17");

    @DynamicPropertySource
    static void props(DynamicPropertyRegistry r) {
        r.add("spring.datasource.url", PG::getJdbcUrl);
        r.add("spring.datasource.username", PG::getUsername);
        r.add("spring.datasource.password", PG::getPassword);
    }

    @Autowired OnCallFacade facade;
    @Autowired JdbcTemplate jdbc;

    @Test
    void concurrentOffDutyRequests_keepOneDoctorOnDuty() throws Exception {
        jdbc.update("INSERT INTO on_call (shift_id, doctor) VALUES (1, 'alice'), (1, 'bob')");
        var a = CompletableFuture.supplyAsync(() -> call(1, "alice"));
        var b = CompletableFuture.supplyAsync(() -> call(1, "bob"));
        assertThat(java.util.List.of(a.get(), b.get()))
                .containsExactlyInAnyOrder(OnCallRepository.Result.OFF_DUTY, OnCallRepository.Result.REJECTED_LAST_ON_DUTY);
        assertThat(jdbc.queryForObject("SELECT count(*) FROM on_call WHERE shift_id = 1 AND on_duty", Long.class))
                .isEqualTo(1L);
    }

    private OnCallRepository.Result call(int shift, String doctor) {
        try {
            return facade.goOffDuty(shift, doctor);
        } catch (java.sql.SQLException e) {
            throw new IllegalStateException(e);
        }
    }
}

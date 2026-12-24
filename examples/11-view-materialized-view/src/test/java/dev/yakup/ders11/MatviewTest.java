package dev.yakup.ders11;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DataAccessException;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.time.Duration;
import java.time.LocalDate;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class MatviewTest extends PostgresTestBase {

    private static final Duration LOCK_TIMEOUT = Duration.ofMillis(500);
    private static final Duration STATEMENT_TIMEOUT = Duration.ofMinutes(1);

    @Autowired MatviewRefresher refresher;
    @Autowired MatviewFreshness freshness;
    @Autowired DailySalesRepository dailySales;
    @Autowired PlatformTransactionManager txManager;

    @BeforeEach
    void data() {
        jdbc.execute("TRUNCATE orders, customers, matview_refresh_log");
        jdbc.execute("INSERT INTO customers SELECT g, 'Musteri ' || g, (ARRAY['Marmara','Ege','Akdeniz'])[1 + g % 3] " +
                     "FROM generate_series(1, 1000) g");
        jdbc.execute("INSERT INTO orders SELECT g, 1 + g % 1000, CASE WHEN g % 5 = 0 THEN 'NEW' ELSE 'PAID' END, 100, " +
                     "timestamptz '2026-12-24 00:00+03' - (g % 43200) * interval '1 minute' FROM generate_series(1, 50000) g");
        jdbc.execute("ANALYZE customers");
        jdbc.execute("ANALYZE orders");
        jdbc.execute("REFRESH MATERIALIZED VIEW mv_daily_sales");
    }

    @Test
    void view_inlineEdilir_veGereksizLeftJoinKaldirilir() {
        String onlyOrderColumns = plan("SELECT id, amount FROM v_order_details WHERE customer_id = 42");
        assertThat(onlyOrderColumns).contains("orders_customer_id_idx").doesNotContain("customers");

        String withCustomerColumn = plan("SELECT id, region FROM v_order_details WHERE customer_id = 42");
        assertThat(withCustomerColumn).contains("customers_pkey");
    }

    @Test
    void matviewEskiVeriyiGosterir_refreshSonrasiGuncellenir_veLoglanir() {
        LocalDate today = LocalDate.of(2026, 12, 24);
        long before = paidOrdersOn(today);

        jdbc.update("INSERT INTO orders SELECT 100000 + g, 1, 'PAID', 100, timestamptz '2026-12-24 12:00+03' " +
                    "FROM generate_series(1, 10) g");
        assertThat(paidOrdersOn(today)).as("refresh'ten önce matview eski").isEqualTo(before);
        assertThat(freshness.isStale("mv_daily_sales", Duration.ofMinutes(10))).as("hiç loglanmamış = bayat").isTrue();

        assertThat(refresher.refresh("mv_daily_sales", true, LOCK_TIMEOUT, STATEMENT_TIMEOUT))
                .isEqualTo(RefreshResult.REFRESHED);

        assertThat(paidOrdersOn(today)).isEqualTo(before + 10);
        assertThat(freshness.isStale("mv_daily_sales", Duration.ofMinutes(10))).isFalse();
    }

    @Test
    void concurrentlyRefreshOkuyuculariBloklamaz() throws Exception {
        try (HeldRefresh held = holdRefresh(true)) {
            List<DailySales> rows = readWithLockTimeout();
            assertThat(rows).isNotEmpty();
            held.release();
        }
    }

    @Test
    void normalRefreshOkuyuculariBloklar() throws Exception {
        try (HeldRefresh held = holdRefresh(false)) {
            assertThatThrownBy(this::readWithLockTimeout)
                    .isInstanceOf(DataAccessException.class)
                    .hasMessageContaining("lock timeout");
            held.release();
        }
    }

    @Test
    void ikinciRefreshBeklemedenAtlanir() throws Exception {
        try (HeldRefresh held = holdRefresh(true)) {
            assertThat(refresher.refresh("mv_daily_sales", true, LOCK_TIMEOUT, STATEMENT_TIMEOUT))
                    .isEqualTo(RefreshResult.SKIPPED_ALREADY_RUNNING);
            held.release();
        }
    }

    @Test
    void uzunOkumaVarkenRefreshKuyrugaGirmez_lockTimeoutIleVazgecer() throws Exception {
        CountDownLatch reading = new CountDownLatch(1);
        CountDownLatch done = new CountDownLatch(1);
        TransactionTemplate tx = new TransactionTemplate(txManager);
        CompletableFuture<Void> longReport = CompletableFuture.runAsync(() -> tx.executeWithoutResult(s -> {
            jdbc.queryForObject("SELECT count(*) FROM mv_daily_sales", Long.class);   // AccessShareLock tx sonuna kadar
            reading.countDown();
            await(done);
        }));
        try {
            assertThat(reading.await(10, TimeUnit.SECONDS)).isTrue();
            assertThatThrownBy(() -> refresher.refresh("mv_daily_sales", false, LOCK_TIMEOUT, STATEMENT_TIMEOUT))
                    .isInstanceOf(DataAccessException.class)
                    .hasMessageContaining("lock timeout");
            // refresh vazgeçtiği için yeni okumalar kuyrukta beklemiyor
            assertThat(readWithLockTimeout()).isNotEmpty();
        } finally {
            done.countDown();
            longReport.get(10, TimeUnit.SECONDS);
        }
    }

    // --- yardımcılar ---------------------------------------------------------------------------

    private long paidOrdersOn(LocalDate day) {
        return dailySales.since(day).stream().filter(d -> d.day().equals(day)).mapToLong(DailySales::orderCount).sum();
    }

    private String plan(String sql) {
        return String.join("\n", jdbc.queryForList("EXPLAIN (COSTS OFF) " + sql, String.class));
    }

    /** Dashboard okuması gibi: kilit 500 ms'de alınamazsa hata. */
    private List<DailySales> readWithLockTimeout() {
        return new TransactionTemplate(txManager).execute(s -> {
            jdbc.execute("SET LOCAL lock_timeout = '500ms'");
            return dailySales.since(LocalDate.of(2026, 11, 24));
        });
    }

    /** Başka bir thread'de REFRESH çalıştırır ve transaction'ı release() çağrılana kadar açık tutar (kilitler duruyor). */
    private HeldRefresh holdRefresh(boolean concurrently) throws InterruptedException {
        CountDownLatch refreshed = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);
        TransactionTemplate tx = new TransactionTemplate(txManager);
        CompletableFuture<Void> future = CompletableFuture.runAsync(() -> tx.executeWithoutResult(s -> {
            jdbc.queryForObject("SELECT pg_advisory_xact_lock(hashtextextended('public.mv_daily_sales', 11))", Object.class);
            jdbc.execute("REFRESH MATERIALIZED VIEW " + (concurrently ? "CONCURRENTLY " : "") + "mv_daily_sales");
            refreshed.countDown();
            await(release);
        }));
        assertThat(refreshed.await(30, TimeUnit.SECONDS)).isTrue();
        return new HeldRefresh(release, future);
    }

    private static void await(CountDownLatch latch) {
        try {
            latch.await(30, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private record HeldRefresh(CountDownLatch latch, CompletableFuture<Void> future) implements AutoCloseable {
        void release() {
            latch.countDown();
        }

        @Override
        public void close() throws Exception {
            latch.countDown();
            future.get(30, TimeUnit.SECONDS);
        }
    }
}

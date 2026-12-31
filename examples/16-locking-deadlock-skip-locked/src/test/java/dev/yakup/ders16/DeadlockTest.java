package dev.yakup.ders16;

import org.junit.jupiter.api.Test;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

class DeadlockTest extends PostgresTestBase {

    private final TransferDao dao = new TransferDao();

    @Test
    void tersSiradaKilitDeadlockUretirVeKurbanRollbackOlur() throws Exception {
        Connection a = session();
        Connection b = session();
        update(a, "SET deadlock_timeout = '100ms'");
        update(b, "SET deadlock_timeout = '100ms'");

        // A 1'i, B 2'yi kilitler; sonra çapraz bekleme.
        dao.addBalance(a, 1, new BigDecimal("-50"));
        dao.addBalance(b, 2, new BigDecimal("-70"));

        CompletableFuture<Throwable> fb = CompletableFuture.supplyAsync(() -> attempt(b, 1, "70"));
        Thread.sleep(50);
        Throwable ea = attempt(a, 2, "50");
        Throwable eb = fb.get(10, TimeUnit.SECONDS);

        // Tam olarak biri deadlock kurbanı olur, diğeri devam eder.
        List<Throwable> errors = new ArrayList<>();
        if (ea != null) errors.add(ea);
        if (eb != null) errors.add(eb);
        assertThat(errors).hasSize(1);
        assertThat(PgErrors.sqlState(errors.get(0))).isEqualTo(PgErrors.DEADLOCK);
        assertThat(PgErrors.isRetryable(errors.get(0))).isTrue();

        Connection winner = ea == null ? a : b;
        Connection loser = ea == null ? b : a;
        winner.commit();
        loser.rollback();
        // Kaybedenin yarım transferi geri alındı: toplam para korunur.
        assertThat(queryLong("SELECT sum(balance)::bigint FROM accounts WHERE id IN (1, 2)")).isEqualTo(20000);
    }

    private Throwable attempt(Connection c, long id, String amount) {
        try {
            dao.addBalance(c, id, new BigDecimal(amount));
            return null;
        } catch (SQLException e) {
            return e;
        }
    }

    @Test
    void siraliKilitleEszamanliTersYonluTransferlerdeDeadlockOlmaz() throws Exception {
        assertThat(runConcurrentTransfers(true)).isZero();
        assertThat(queryLong("SELECT sum(balance)::bigint FROM accounts WHERE id <= 4")).isEqualTo(40000);
    }

    @Test
    void naiveKilitSirasiYukAltindaDeadlockUretir() throws Exception {
        assertThat(runConcurrentTransfers(false)).isPositive();
        // Deadlock'lar rollback olduğu için para yine korunur; kaybolan şey throughput ve kullanıcı isteği.
        assertThat(queryLong("SELECT sum(balance)::bigint FROM accounts WHERE id <= 4")).isEqualTo(40000);
    }

    /** 8 thread × 40 transfer, 4 sıcak hesap arasında rastgele yönde. @return deadlock sayısı */
    private int runConcurrentTransfers(boolean ordered) throws Exception {
        AtomicInteger deadlocks = new AtomicInteger();
        CountDownLatch start = new CountDownLatch(1);
        ExecutorService pool = Executors.newFixedThreadPool(8);
        List<CompletableFuture<Void>> fs = new ArrayList<>();
        for (int t = 0; t < 8; t++) {
            final int seed = t;
            fs.add(CompletableFuture.runAsync(() -> {
                java.util.Random r = new java.util.Random(seed);
                try (Connection c = DS.getConnection()) {
                    c.setAutoCommit(false);
                    try (var st = c.createStatement()) {
                        st.execute("SET deadlock_timeout = '50ms'");
                    }
                    c.commit();
                    start.await();
                    for (int i = 0; i < 40; i++) {
                        long from = 1 + r.nextInt(4);
                        long to = 1 + (from + r.nextInt(3)) % 4;
                        try {
                            dao.transfer(c, from, to, BigDecimal.ONE, ordered);
                            try (var st = c.createStatement()) {
                                st.execute("SELECT pg_sleep(0.002)");
                            }
                            c.commit();
                        } catch (SQLException e) {
                            c.rollback();
                            if (PgErrors.is(e, PgErrors.DEADLOCK)) {
                                deadlocks.incrementAndGet();
                            } else {
                                throw e;
                            }
                        }
                    }
                } catch (Exception e) {
                    throw new RuntimeException(e);
                }
            }, pool));
        }
        start.countDown();
        CompletableFuture.allOf(fs.toArray(CompletableFuture[]::new)).get(60, TimeUnit.SECONDS);
        pool.shutdown();
        return deadlocks.get();
    }
}

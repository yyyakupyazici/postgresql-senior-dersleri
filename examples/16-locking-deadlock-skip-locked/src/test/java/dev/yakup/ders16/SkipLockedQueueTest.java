package dev.yakup.ders16;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.SQLException;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class SkipLockedQueueTest extends PostgresTestBase {

    private final JobQueueDao dao = new JobQueueDao();

    @Test
    void ikiWorkerAyniAndaFarkliIsleriAlir() throws Exception {
        Connection w1 = session();
        Connection w2 = session();
        List<JobQueueDao.Job> a = dao.claim(w1, "invoice", "w1", 10, Duration.ofMinutes(5));
        List<JobQueueDao.Job> b = dao.claim(w2, "invoice", "w2", 10, Duration.ofMinutes(5));  // w1 commit etmedi
        assertThat(a).hasSize(10);
        assertThat(b).hasSize(10);
        assertThat(a.stream().map(JobQueueDao.Job::id)).doesNotContainAnyElementsOf(b.stream().map(JobQueueDao.Job::id).toList());
    }

    @Test
    void nowaitKilitliSatirdaHemenHataVerir() throws Exception {
        Connection w1 = session();
        dao.claim(w1, "invoice", "w1", 1, Duration.ofMinutes(5));
        Connection w2 = session();
        long t0 = System.nanoTime();
        assertThatThrownBy(() -> update(w2, "SELECT id FROM jobs WHERE status = 'pending' ORDER BY run_after, id LIMIT 1 FOR UPDATE NOWAIT"))
                .satisfies(e -> assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.LOCK_NOT_AVAILABLE));
        assertThat(Duration.ofNanos(System.nanoTime() - t0)).isLessThan(Duration.ofMillis(500));
    }

    @Test
    void sekizWorkerKuyruguBosaltirHerIsTamBirKezIslenir() throws Exception {
        ConcurrentHashMap<Long, AtomicInteger> processed = new ConcurrentHashMap<>();
        ExecutorService pool = Executors.newFixedThreadPool(8);
        List<CompletableFuture<Void>> fs = new ArrayList<>();
        for (int t = 0; t < 8; t++) {
            String worker = "w" + t;
            fs.add(CompletableFuture.runAsync(() -> {
                try (Connection c = DS.getConnection()) {
                    c.setAutoCommit(false);
                    while (true) {
                        List<JobQueueDao.Job> jobs = dao.claim(c, "invoice", worker, 10, Duration.ofMinutes(5));
                        c.commit();                       // claim kısa transaction: kilit hemen bırakılır
                        if (jobs.isEmpty()) {
                            return;
                        }
                        for (JobQueueDao.Job j : jobs) {  // "iş" transaction dışında
                            processed.computeIfAbsent(j.id(), k -> new AtomicInteger()).incrementAndGet();
                            assertThat(dao.complete(c, j.id(), worker)).isTrue();
                        }
                        c.commit();
                    }
                } catch (SQLException e) {
                    throw new RuntimeException(e);
                }
            }, pool));
        }
        CompletableFuture.allOf(fs.toArray(CompletableFuture[]::new)).get(60, TimeUnit.SECONDS);
        pool.shutdown();

        assertThat(processed).hasSize(2000);
        assertThat(processed.values()).allMatch(n -> n.get() == 1);
        assertThat(queryLong("SELECT count(*) FROM jobs WHERE status = 'done'")).isEqualTo(2000);
    }

    @Test
    void leaseDolanIsReaperIleGeriAlinirZombiWorkerTamamlayamaz() throws Exception {
        Connection c = session();
        List<JobQueueDao.Job> jobs = dao.claim(c, "invoice", "zombi", 3, Duration.ofSeconds(1));
        c.commit();
        update(c, "UPDATE jobs SET lease_until = now() - interval '1 second' WHERE locked_by = 'zombi'");
        assertThat(dao.reap(c, 3)).isEqualTo(3);
        c.commit();

        assertThat(dao.complete(c, jobs.get(0).id(), "zombi")).isFalse();
        assertThat(queryLong("SELECT count(*) FROM jobs WHERE status = 'pending' AND attempts = 1 AND run_after > now()")).isEqualTo(3);
    }

    @Test
    void ucDenemedenSonraIsDeadOlur() throws Exception {
        Connection c = session();
        update(c, "UPDATE jobs SET attempts = 2 WHERE id = 1");
        update(c, "UPDATE jobs SET run_after = now() - interval '1 hour' WHERE id = 1");
        c.commit();
        List<JobQueueDao.Job> jobs = dao.claim(c, "invoice", "w", 1, Duration.ofSeconds(1));
        assertThat(jobs).extracting(JobQueueDao.Job::id, JobQueueDao.Job::attempts).containsExactly(org.assertj.core.groups.Tuple.tuple(1L, 3));
        update(c, "UPDATE jobs SET lease_until = now() - interval '1 second' WHERE id = 1");
        dao.reap(c, 3);
        c.commit();
        assertThat(queryLong("SELECT count(*) FROM jobs WHERE id = 1 AND status = 'dead'")).isEqualTo(1);
    }
}

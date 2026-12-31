package dev.yakup.ders16;

import org.junit.jupiter.api.Test;

import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.assertj.core.api.Assertions.assertThat;

class SchedulerLockTest extends PostgresTestBase {

    @Test
    void ayniAndaCalisanBesPoddanSadeceBiriIsiYapar() throws Exception {
        SchedulerLock lock = new SchedulerLock(DS);
        AtomicInteger ran = new AtomicInteger();
        CountDownLatch inside = new CountDownLatch(1);
        CountDownLatch release = new CountDownLatch(1);

        CompletableFuture<Boolean> first = CompletableFuture.supplyAsync(() -> {
            try {
                return lock.runExclusive("gece-fatura-job", c -> {
                    ran.incrementAndGet();
                    inside.countDown();
                    try {
                        release.await(5, TimeUnit.SECONDS);
                    } catch (InterruptedException e) {
                        Thread.currentThread().interrupt();
                    }
                });
            } catch (Exception e) {
                throw new RuntimeException(e);
            }
        });
        assertThat(inside.await(5, TimeUnit.SECONDS)).isTrue();

        List<Boolean> others = new ArrayList<>();
        for (int i = 0; i < 4; i++) {
            others.add(lock.runExclusive("gece-fatura-job", c -> ran.incrementAndGet()));
        }
        // Başka isimli job engellenmez:
        assertThat(lock.runExclusive("baska-job", c -> { })).isTrue();
        release.countDown();

        assertThat(first.get(5, TimeUnit.SECONDS)).isTrue();
        assertThat(others).containsOnly(false);
        assertThat(ran).hasValue(1);
        // Transaction bitti, kilit kendiliğinden bırakıldı:
        assertThat(lock.runExclusive("gece-fatura-job", c -> ran.incrementAndGet())).isTrue();
        assertThat(queryLong("SELECT count(*) FROM pg_locks WHERE locktype = 'advisory'")).isZero();
    }
}

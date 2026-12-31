package dev.yakup.ders16;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.time.Duration;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class LockTimeoutTest extends PostgresTestBase {

    @Test
    void setLocalLockTimeoutBeklemeyiSinirlarVeTransactionBitinceSifirlanir() throws Exception {
        Connection holder = session();
        update(holder, "UPDATE accounts SET balance = balance WHERE id = 7");

        Connection c = session();
        update(c, "SET LOCAL lock_timeout = '200ms'");
        long t0 = System.nanoTime();
        assertThatThrownBy(() -> update(c, "UPDATE accounts SET balance = balance + 1 WHERE id = 7"))
                .satisfies(e -> assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.LOCK_NOT_AVAILABLE));
        Duration waited = Duration.ofNanos(System.nanoTime() - t0);
        assertThat(waited).isBetween(Duration.ofMillis(150), Duration.ofMillis(1500));
        c.rollback();
        // SET LOCAL transaction'la birlikte gitti (havuzdaki bağlantıya sızmaz):
        assertThat(queryString(c, "SHOW lock_timeout")).isEqualTo("0");
    }

    @Test
    void fkInsertParentaForKeyShareKoyarKeyOlmayanUpdateBeklemezKeyDegisimiBekler() throws Exception {
        Connection child = session();
        update(child, "INSERT INTO orders (customer_id, amount) VALUES (42, 10)");

        Connection parent = session();
        update(parent, "SET lock_timeout = '300ms'");
        assertThat(update(parent, "UPDATE customers SET name = 'Yeni' WHERE id = 42")).isEqualTo(1);
        assertThat(update(parent, "UPDATE customers SET email = email WHERE id = 42")).isEqualTo(1);
        parent.commit();

        assertThatThrownBy(() -> update(parent, "UPDATE customers SET email = 'yeni@ornek.com' WHERE id = 42"))
                .satisfies(e -> assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.LOCK_NOT_AVAILABLE));
        parent.rollback();
        assertThatThrownBy(() -> update(parent, "SELECT id FROM customers WHERE id = 42 FOR UPDATE"))
                .satisfies(e -> assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.LOCK_NOT_AVAILABLE));
        parent.rollback();
        assertThat(queryLong(parent, "SELECT id FROM customers WHERE id = 42 FOR NO KEY UPDATE")).isEqualTo(42);  // beklemez
    }

    @Test
    void lockTimeoutsuzAlterTableKuyrukOlusturur_lockTimeoutluAlterKuyruguKisaTutar() throws Exception {
        Connection report = session();
        queryLong(report, "SELECT count(*) FROM orders");          // AccessShareLock, tx açık

        Connection migration = session();
        update(migration, "SET lock_timeout = '500ms'");
        CompletableFuture<Throwable> alter = CompletableFuture.supplyAsync(() -> {
            try {
                update(migration, "ALTER TABLE orders ADD COLUMN note text");
                return null;
            } catch (Exception e) {
                return e;
            }
        });
        Thread.sleep(100);

        // ALTER kuyrukta beklerken sıradan bir okuma da onun arkasında bekler...
        Connection api = session();
        long t0 = System.nanoTime();
        queryLong(api, "SELECT count(*) FROM orders WHERE customer_id = 1");
        Duration apiWait = Duration.ofNanos(System.nanoTime() - t0);

        Throwable e = alter.get(5, TimeUnit.SECONDS);
        assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.LOCK_NOT_AVAILABLE);
        // ...ama sadece ALTER'ın lock_timeout'u kadar (~400 ms kalan), sonsuza kadar değil.
        assertThat(apiWait).isBetween(Duration.ofMillis(200), Duration.ofMillis(1500));
    }

    @Test
    void statementTimeoutUzunSorguyuIptalEder() throws Exception {
        Connection c = session();
        update(c, "SET LOCAL statement_timeout = '100ms'");
        assertThatThrownBy(() -> update(c, "SELECT pg_sleep(2)"))
                .satisfies(e -> assertThat(PgErrors.sqlState(e)).isEqualTo(PgErrors.QUERY_CANCELED));
    }
}

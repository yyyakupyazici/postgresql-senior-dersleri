package dev.yakup.ders15;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.SQLException;

import static java.sql.Connection.TRANSACTION_READ_COMMITTED;
import static java.sql.Connection.TRANSACTION_REPEATABLE_READ;
import static java.sql.Connection.TRANSACTION_SERIALIZABLE;
import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

/** Dersteki anomalileri iki gerçek JDBC bağlantısıyla, deterministik sırayla üretir. */
class IsolationAnomaliesTest extends PostgresTestBase {

    private static final String READ_BAL = "SELECT balance FROM accounts WHERE id = 1";

    @Test
    void readCommitted_seesOtherCommitsMidTransaction_nonRepeatableRead() throws SQLException {
        Connection a = session(TRANSACTION_READ_COMMITTED);
        Connection b = session(TRANSACTION_READ_COMMITTED);
        assertThat(queryLong(a, READ_BAL)).isEqualTo(1000);
        update(b, "UPDATE accounts SET balance = balance - 300 WHERE id = 1");
        b.commit();
        assertThat(queryLong(a, READ_BAL)).isEqualTo(700);       // aynı transaction, farklı sonuç
    }

    @Test
    void repeatableRead_keepsSnapshot_noNonRepeatableReadNoPhantom() throws SQLException {
        Connection a = session(TRANSACTION_REPEATABLE_READ);
        Connection b = session(TRANSACTION_READ_COMMITTED);
        assertThat(queryLong(a, READ_BAL)).isEqualTo(1000);
        long countBefore = queryLong(a, "SELECT count(*) FROM accounts");
        update(b, "UPDATE accounts SET balance = 0 WHERE id = 1");
        update(b, "INSERT INTO accounts VALUES (5000, 'yeni', 1, 0)");
        b.commit();
        assertThat(queryLong(a, READ_BAL)).isEqualTo(1000);
        assertThat(queryLong(a, "SELECT count(*) FROM accounts")).isEqualTo(countBefore);  // phantom yok
    }

    @Test
    void readCommitted_readModifyWrite_losesUpdate() throws SQLException {
        Connection a = session(TRANSACTION_READ_COMMITTED);
        Connection b = session(TRANSACTION_READ_COMMITTED);
        long aRead = queryLong(a, READ_BAL);
        long bRead = queryLong(b, READ_BAL);
        update(a, "UPDATE accounts SET balance = " + (aRead + 100) + " WHERE id = 1");
        a.commit();
        update(b, "UPDATE accounts SET balance = " + (bRead + 100) + " WHERE id = 1");
        b.commit();
        assertThat(queryLong(READ_BAL)).isEqualTo(1100);          // 1200 olmalıydı: A'nın +100'ü kayboldu
    }

    @Test
    void repeatableRead_secondWriterGetsSerializationFailure() throws SQLException {
        Connection a = session(TRANSACTION_READ_COMMITTED);
        Connection b = session(TRANSACTION_REPEATABLE_READ);
        long aRead = queryLong(a, READ_BAL);
        long bRead = queryLong(b, READ_BAL);                     // B'nin snapshot'ı burada alınır
        update(a, "UPDATE accounts SET balance = " + (aRead + 100) + " WHERE id = 1");
        a.commit();
        assertThatThrownBy(() -> update(b, "UPDATE accounts SET balance = " + (bRead + 100) + " WHERE id = 1"))
                .isInstanceOf(SQLException.class)
                .extracting(e -> ((SQLException) e).getSQLState()).isEqualTo("40001");
        // hata sonrası transaction kullanılamaz: her komut 25P02 alır, sadece ROLLBACK
        assertThatThrownBy(() -> queryLong(b, "SELECT 1"))
                .extracting(e -> ((SQLException) e).getSQLState()).isEqualTo("25P02");
        b.rollback();
        assertThat(queryLong(READ_BAL)).isEqualTo(1100);
    }

    @Test
    void readCommitted_conditionalUpdate_isRecheckedAgainstLatestRow() throws Exception {
        exec("UPDATE accounts SET balance = 150 WHERE id = 2");
        Connection a = session(TRANSACTION_READ_COMMITTED);
        Connection b = session(TRANSACTION_READ_COMMITTED);
        String withdraw = "UPDATE accounts SET balance = balance - 100 WHERE id = 2 AND balance >= 100";
        assertThat(update(a, withdraw)).isEqualTo(1);
        var blocked = java.util.concurrent.CompletableFuture.supplyAsync(() -> {
            try {
                return update(b, withdraw);                       // A'nın row lock'unu bekler
            } catch (SQLException e) {
                throw new IllegalStateException(e);
            }
        });
        Thread.sleep(300);
        assertThat(blocked).isNotDone();
        a.commit();
        assertThat(blocked.get()).isZero();                       // WHERE yeni satırda (50) tekrar değerlendirildi
        b.commit();
        assertThat(queryLong("SELECT balance FROM accounts WHERE id = 2")).isEqualTo(50);
    }

    @Test
    void repeatableRead_allowsWriteSkew() throws SQLException {
        OnCallRepository repo = new OnCallRepository();
        Connection a = session(TRANSACTION_REPEATABLE_READ);
        Connection b = session(TRANSACTION_REPEATABLE_READ);
        assertThat(repo.goOffDuty(a, 7, "alice")).isEqualTo(OnCallRepository.Result.OFF_DUTY);
        assertThat(repo.goOffDuty(b, 7, "bob")).isEqualTo(OnCallRepository.Result.OFF_DUTY);
        a.commit();
        b.commit();                                               // ikisi de başarılı
        assertThat(queryLong("SELECT count(*) FROM on_call WHERE shift_id = 7 AND on_duty")).isZero();
    }

    @Test
    void serializable_preventsWriteSkew() throws SQLException {
        OnCallRepository repo = new OnCallRepository();
        Connection a = session(TRANSACTION_SERIALIZABLE);
        Connection b = session(TRANSACTION_SERIALIZABLE);
        repo.goOffDuty(a, 7, "alice");
        repo.goOffDuty(b, 7, "bob");
        a.commit();
        assertThatThrownBy(b::commit)                             // hata COMMIT anında geliyor
                .extracting(e -> ((SQLException) e).getSQLState()).isEqualTo("40001");
        assertThat(queryLong("SELECT count(*) FROM on_call WHERE shift_id = 7 AND on_duty")).isEqualTo(1);
    }

    @Test
    void serializable_differentShiftsWithIndex_noFalsePositive() throws SQLException {
        OnCallRepository repo = new OnCallRepository();
        Connection a = session(TRANSACTION_SERIALIZABLE);
        Connection b = session(TRANSACTION_SERIALIZABLE);
        repo.goOffDuty(a, 7, "alice");
        repo.goOffDuty(b, 1500, "bob");
        a.commit();
        b.commit();                                               // PK (shift_id, doctor): dar SIRead lock'lar
        assertThat(queryLong("SELECT count(*) FROM on_call WHERE NOT on_duty")).isEqualTo(2);
    }
}

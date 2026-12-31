package dev.yakup.ders16;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;

/**
 * Spring katmanı: sıralı kilit + transaction'a özel lock_timeout.
 * Retry (40P01 / 40001) bu metodun DIŞINDA, ayrı bir bean'de yapılmalı (Ders 15: TxRetry / facade).
 */
@Service
public class TransferService {

    private final JdbcTemplate jdbc;

    public TransferService(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    @Transactional
    public void transfer(long from, long to, BigDecimal amount) {
        // SET LOCAL: sadece bu transaction için. Hikari bağlantıyı havuza geri verince etkisi kalmaz.
        jdbc.execute("SET LOCAL lock_timeout = '2s'");
        jdbc.queryForList("SELECT id FROM accounts WHERE id IN (?, ?) ORDER BY id FOR NO KEY UPDATE",
                Long.class, from, to);
        jdbc.update("UPDATE accounts SET balance = balance - ? WHERE id = ?", amount, from);
        jdbc.update("UPDATE accounts SET balance = balance + ? WHERE id = ?", amount, to);
    }
}

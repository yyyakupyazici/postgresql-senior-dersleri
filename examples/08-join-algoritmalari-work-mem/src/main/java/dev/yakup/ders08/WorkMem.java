package dev.yakup.ders08;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionSynchronizationManager;

/** work_mem'i yalnızca içinde bulunulan transaction için yükseltir. */
@Component
public class WorkMem {

    static final int MAX_MB = 256;

    private final JdbcTemplate jdbc;

    public WorkMem(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    /**
     * set_config(..., true) = SET LOCAL: commit/rollback'te kendiliğinden geri döner.
     * Transaction yoksa ayar hemen kaybolur ve kimse fark etmez; bu yüzden sessiz kalmak yerine hata veriyoruz.
     * Düz SET kullansaydık ayar, bağlantı havuza dönünce bir sonraki isteğe bulaşırdı.
     */
    public void raiseForCurrentTransaction(int megabytes) {
        if (megabytes < 1 || megabytes > MAX_MB) {
            throw new IllegalArgumentException("work_mem 1-" + MAX_MB + " MB arasında olmalı: " + megabytes);
        }
        if (!TransactionSynchronizationManager.isActualTransactionActive()) {
            throw new IllegalStateException("work_mem yükseltmek için aktif bir transaction gerekir");
        }
        jdbc.queryForObject("SELECT set_config('work_mem', ?, true)", String.class, megabytes + "MB");
    }
}

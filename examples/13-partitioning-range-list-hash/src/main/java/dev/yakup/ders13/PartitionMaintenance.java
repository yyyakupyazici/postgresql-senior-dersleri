package dev.yakup.ders13;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.dao.PessimisticLockingFailureException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

import java.time.Clock;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;

/**
 * Önümüzdeki N ayın partition'larını idempotent olarak açar.
 *
 * <ul>
 *   <li>CREATE TABLE ... PARTITION OF parent üzerinde kısa süreli ama ACCESS EXCLUSIVE lock ister. Uzun bir sorgu
 *       parent'ı tutuyorsa arkasında kuyruk oluşmasın diye {@code SET LOCAL lock_timeout} ile denenir;
 *       zaman aşımında bir sonraki çalışmada tekrar dener (N ay ileri açtığımız için acele yok).</li>
 *   <li>Her partition ayrı transaction: biri lock alamazsa diğerleri yine açılır.</li>
 *   <li>Birden fazla instance aynı anda çalışırsa: IF NOT EXISTS + pg_advisory_xact_lock ile çakışmaz.</li>
 *   <li>Eski partition'ları silmek (retention) ve pg_partman: Ders 14.</li>
 * </ul>
 */
@Component
public class PartitionMaintenance {

    private static final Logger log = LoggerFactory.getLogger(PartitionMaintenance.class);
    private static final DateTimeFormatter BOUND = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ssXXX");
    private static final long ADVISORY_KEY = 13_000_001L;

    private final JdbcTemplate jdbc;
    private final TransactionTemplate tx;
    private final Clock clock;
    private final int monthsAhead;

    public PartitionMaintenance(JdbcTemplate jdbc, TransactionTemplate tx, Clock clock,
                                @Value("${ders13.partitions.months-ahead:3}") int monthsAhead) {
        this.jdbc = jdbc;
        this.tx = tx;
        this.clock = clock;
        this.monthsAhead = monthsAhead;
    }

    @EventListener(ApplicationReadyEvent.class)
    public void onStartup() {
        ensureMonthlyPartitions("events", YearMonth.now(clock.withZone(ZoneOffset.UTC)), monthsAhead);
    }

    @Scheduled(cron = "${ders13.partitions.maintenance-cron:0 15 3 * * *}", zone = "UTC")
    public void nightly() {
        onStartup();
    }

    /** {@code fromMonth} dahil, ondan sonraki {@code monthsAhead} ay için partition açar. Yeni açılanları döndürür. */
    public List<String> ensureMonthlyPartitions(String parent, YearMonth fromMonth, int monthsAhead) {
        List<String> created = new ArrayList<>();
        for (int i = 0; i <= monthsAhead; i++) {
            YearMonth month = fromMonth.plusMonths(i);
            String name = MonthlyPartitions.name(parent, month);
            Boolean isNew;
            try {
                isNew = tx.execute(status -> {
                jdbc.execute("SET LOCAL lock_timeout = '2s'");
                jdbc.queryForObject("SELECT pg_advisory_xact_lock(?)", Object.class, ADVISORY_KEY);
                if (exists(name)) {
                    return false;
                }
                // Tablo adı ve sınırlar bind parametresi olamaz (DDL). Ad bizim ürettiğimiz sabit kalıp,
                // sınırlar da OffsetDateTime'dan formatlanıyor: kullanıcı girdisi yok.
                jdbc.execute("CREATE TABLE %s PARTITION OF %s FOR VALUES FROM ('%s') TO ('%s')".formatted(
                        quoteIdent(name), quoteIdent(parent),
                        MonthlyPartitions.from(month).format(BOUND),
                        MonthlyPartitions.to(month).format(BOUND)));
                return true;
                });
            } catch (PessimisticLockingFailureException e) {
                // lock_timeout (55P03): parent'ı uzun süre tutan bir sorgu var. Kuyruğa girip herkesi
                // bekletmek yerine vazgeç; bir sonraki çalışmada tekrar denenecek. Bunun için alarm: monthsCovered().
                log.warn("Partition açılamadı, lock alınamadı: {} ({})", name, e.getMostSpecificCause().getMessage());
                continue;
            }
            if (Boolean.TRUE.equals(isNew)) {
                log.info("Partition açıldı: {}", name);
                created.add(name);
            }
        }
        return created;
    }

    /** Alarm için: bugünden itibaren kaç ay ileriye partition var? 0 ise ay başında insert'ler patlar. */
    public int monthsCovered(String parent) {
        YearMonth month = YearMonth.now(clock.withZone(ZoneOffset.UTC));
        int covered = 0;
        while (exists(MonthlyPartitions.name(parent, month.plusMonths(covered))) && covered < 120) {
            covered++;
        }
        return covered;
    }

    private boolean exists(String name) {
        return Boolean.TRUE.equals(jdbc.queryForObject(
                "SELECT to_regclass(?) IS NOT NULL", Boolean.class, quoteIdent(name)));
    }

    private static String quoteIdent(String ident) {
        if (!ident.matches("[a-z_][a-z0-9_]*")) {
            throw new IllegalArgumentException("Beklenmeyen tablo adı: " + ident);
        }
        return ident;
    }
}

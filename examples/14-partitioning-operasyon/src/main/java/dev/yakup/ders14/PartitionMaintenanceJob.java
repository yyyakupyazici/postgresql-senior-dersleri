package dev.yakup.ders14;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.EventListener;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.sql.SQLException;
import java.time.Clock;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.util.List;

/**
 * Partition yaşam döngüsü: yarıda kalan detach'leri bitir, ileriye ay aç, eskiyi at.
 *
 * <p><b>Bilerek @Transactional değil.</b> DETACH CONCURRENTLY ve CREATE INDEX CONCURRENTLY transaction
 * bloğu içinde çalışamaz. Her adım kendi kısa transaction'ında (ya da autocommit) çalışır; biri lock
 * alamazsa diğerleri yine yapılır ve bir sonraki tur tekrar dener.
 *
 * <p>Birden fazla pod: ay açma advisory lock + "var mı" kontrolüyle idempotent. Retention'ı aynı anda iki
 * pod çalıştırırsa biri "already pending detach" / "not a partition" alır ve loglar; zarar yok.
 * Yine de ShedLock ya da tek bir "ops" pod'u tercih edilebilir.
 */
@Component
public class PartitionMaintenanceJob {

    private static final Logger log = LoggerFactory.getLogger(PartitionMaintenanceJob.class);

    private final PartitionOps ops;
    private final PartitionProperties props;
    private final Clock clock;

    public PartitionMaintenanceJob(PartitionOps ops, PartitionProperties props, Clock clock) {
        this.ops = ops;
        this.props = props;
        this.clock = clock;
    }

    @EventListener(ApplicationReadyEvent.class)
    public void onStartup() {
        run();
    }

    @Scheduled(cron = "${ders14.partitions.maintenance-cron:0 20 * * * *}", zone = "UTC")
    public void run() {
        YearMonth now = YearMonth.now(clock.withZone(ZoneOffset.UTC));
        String parent = props.parent();
        try {
            List<String> finalized = ops.finalizePendingDetaches(parent, props.detachTimeout());
            if (!finalized.isEmpty()) {
                log.warn("Yarıda kalmış detach tamamlandı: {}", finalized);
            }
        } catch (SQLException e) {
            log.error("finalize başarısız, sonraki turda tekrar", e);
        }
        for (int i = 0; i <= props.monthsAhead(); i++) {
            YearMonth m = now.plusMonths(i);
            try {
                if (ops.createMonthViaAttach(parent, m)) {
                    log.info("Partition açıldı: {}", PartitionOps.partitionName(parent, m));
                }
            } catch (SQLException e) {
                // 55P03 lock_not_available: parent'ta uzun bir DDL/lock var. Acele yok, N ay ilerideyiz.
                log.warn("Partition açılamadı ({}), sonraki turda tekrar: {}", m, e.getMessage());
            }
        }
        try {
            List<String> dropped = ops.dropMonthsBefore(parent, now.minusMonths(props.retentionMonths()), props.detachTimeout());
            if (!dropped.isEmpty()) {
                log.info("Retention: silindi {}", dropped);
            }
        } catch (SQLException e) {
            log.warn("Retention bu turda yapılamadı: {}", e.getMessage());
        }
        try {
            int covered = ops.monthsCovered(parent, now);
            if (covered < 2) {
                log.error("ALARM: sadece {} ay ileriye partition var", covered);   // Micrometer gauge'a bağla
            }
        } catch (SQLException e) {
            log.error("monthsCovered okunamadı", e);
        }
    }
}

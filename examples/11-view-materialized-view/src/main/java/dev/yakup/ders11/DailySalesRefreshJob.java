package dev.yakup.ders11;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.dao.DataAccessException;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.time.Duration;

/**
 * Her pod'da çalışır; advisory lock sayesinde aynı anda sadece biri gerçekten tazeler.
 * Hata (lock_timeout, statement_timeout) yutulmaz: log + bir sonraki tur. Tazelik alarmı MatviewFreshness'tan.
 */
@Component
public class DailySalesRefreshJob {

    private static final Logger log = LoggerFactory.getLogger(DailySalesRefreshJob.class);

    private final MatviewRefresher refresher;
    private final Duration lockTimeout;
    private final Duration statementTimeout;

    public DailySalesRefreshJob(MatviewRefresher refresher,
                                @Value("${ders11.refresh.lock-timeout:2s}") Duration lockTimeout,
                                @Value("${ders11.refresh.statement-timeout:5m}") Duration statementTimeout) {
        this.refresher = refresher;
        this.lockTimeout = lockTimeout;
        this.statementTimeout = statementTimeout;
    }

    @Scheduled(fixedDelayString = "${ders11.refresh.daily-sales-delay:PT5M}", initialDelayString = "PT30S")
    public void refreshDailySales() {
        try {
            RefreshResult result = refresher.refresh("mv_daily_sales", true, lockTimeout, statementTimeout);
            log.info("mv_daily_sales refresh: {}", result);
        } catch (DataAccessException e) {
            log.warn("mv_daily_sales refresh başarısız, bir sonraki turda denenecek: {}", e.getMostSpecificCause().getMessage());
        }
    }
}

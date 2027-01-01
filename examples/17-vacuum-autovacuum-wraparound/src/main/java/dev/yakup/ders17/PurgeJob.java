package dev.yakup.ders17;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

import java.time.Instant;

/**
 * Gece purge'ü. DİKKAT: metoda @Transactional KOYMA; koyarsan bütün parçalar tek transaction'a girer
 * ve ChunkedPurger'ın bütün faydası kaybolur (o zaman dev DELETE ile aynı şey). ChunkedPurger kendi
 * bağlantısını alıp her parçada commit eder.
 * Çok pod varsa: Ders 16'daki advisory lock ile sadece biri çalışsın.
 */
@Component
class PurgeJob {

    private static final Logger log = LoggerFactory.getLogger(PurgeJob.class);

    private final ChunkedPurger purger;
    private final Ders17Properties props;

    PurgeJob(ChunkedPurger purger, Ders17Properties props) {
        this.purger = purger;
        this.props = props;
    }

    @Scheduled(cron = "0 15 3 * * *", zone = "Europe/Istanbul")
    void purgeOldSessions() {
        Instant cutoff = Instant.now().minus(props.purge().retention());
        ChunkedPurger.Result r = purger.purgeSessionsOlderThan(cutoff);
        log.info("sessions purge: {} satır, {} transaction", r.deleted(), r.transactions());
    }
}

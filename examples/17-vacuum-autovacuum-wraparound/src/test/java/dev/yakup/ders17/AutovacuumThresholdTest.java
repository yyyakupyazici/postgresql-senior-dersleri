package dev.yakup.ders17;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class AutovacuumThresholdTest extends PostgresTestBase {

    private final VacuumHealthDao dao = new VacuumHealthDao(DS);

    @Test
    void perTableReloptionsEsigeYansir() throws Exception {
        seedSessions(100_000, "now()");
        exec("ANALYZE sessions");

        // V1: threshold 1000 + scale_factor 0.02 * 100.000 = 3.000
        VacuumHealthDao.TableVacuumStats s = dao.tableStats(SCHEMA + ".sessions").orElseThrow();
        assertThat(s.threshold()).isEqualTo(3_000);
        assertThat(s.autovacuumEnabled()).isFalse();           // testte kapattık

        exec("ALTER TABLE sessions RESET (autovacuum_vacuum_scale_factor, autovacuum_vacuum_threshold)");
        // Varsayılan: 50 + 0.2 * 100.000 = 20.050  (100M satırlı tabloda 20M dead tuple demek!)
        assertThat(dao.tableStats(SCHEMA + ".sessions").orElseThrow().threshold()).isEqualTo(20_050);
    }

    @Test
    void deadTupleSayisiVeEsikOraniOlculur() throws Exception {
        seedSessions(100_000, "now()");
        exec("ANALYZE sessions");
        exec("UPDATE sessions SET hits = 1 WHERE id <= 6000");
        flushStats();

        VacuumHealthDao.TableVacuumStats s = dao.tableStats(SCHEMA + ".sessions").orElseThrow();
        assertThat(s.deadTuples()).isEqualTo(6_000);
        assertThat(s.thresholdRatio()).isEqualTo(2.0);          // 6.000 / 3.000: autovacuum açık olsaydı tetiklenirdi
    }

    @Test
    void veritabaniXidYasiOkunur() {
        assertThat(dao.databaseXidAges()).isNotEmpty()
                .allSatisfy(a -> assertThat(a.xidAge()).isPositive());
    }
}

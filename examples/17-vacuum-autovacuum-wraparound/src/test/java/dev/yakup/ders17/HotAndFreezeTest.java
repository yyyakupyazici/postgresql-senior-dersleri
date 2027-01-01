package dev.yakup.ders17;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;

import static org.assertj.core.api.Assertions.assertThat;

class HotAndFreezeTest extends PostgresTestBase {

    @Test
    void indexsizKolonGuncellemesiHotIndexliKolonGuncellemesiDegil() throws Exception {
        seedSessions(20_000, "now()");
        exec("VACUUM sessions");
        exec("SELECT pg_stat_reset_single_table_counters('sessions'::regclass)");

        // Tek tek rastgele satır: gerçek OLTP deseni. hits index'siz => HOT olabilir
        for (int i = 0; i < 500; i++) {
            exec("UPDATE sessions SET hits = hits + 1 WHERE id = " + (1 + (i * 37) % 20_000));
        }
        flushStats();
        long upd = queryLong("SELECT n_tup_upd FROM pg_stat_user_tables WHERE relid = 'sessions'::regclass");
        long hot = queryLong("SELECT n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'sessions'::regclass");
        assertThat(upd).isEqualTo(500);
        assertThat(hot).as("fillfactor=90 ve index'siz kolon: neredeyse hepsi HOT").isGreaterThanOrEqualTo(450);

        // created_at index'li => hiçbir güncelleme HOT olamaz
        exec("SELECT pg_stat_reset_single_table_counters('sessions'::regclass)");
        for (int i = 0; i < 200; i++) {
            exec("UPDATE sessions SET created_at = created_at - interval '1 s' WHERE id = " + (1 + i * 53));
        }
        flushStats();
        assertThat(queryLong("SELECT n_tup_hot_upd FROM pg_stat_user_tables WHERE relid = 'sessions'::regclass"))
                .isZero();
    }

    @Test
    void touchAyniDakikaIcindeTekrarYazmaz() throws Exception {
        exec("INSERT INTO sessions (user_id, token, last_seen) VALUES (1, 'tok-1', now() - interval '5 minutes')");
        SessionDao dao = new SessionDao(DS);
        assertThat(dao.touch("tok-1")).isTrue();
        assertThat(dao.touch("tok-1")).as("dakika dolmadan ikinci yazma yok = dead tuple yok").isFalse();
        assertThat(queryLong("SELECT hits FROM sessions WHERE token = 'tok-1'")).isEqualTo(1);
    }

    @Test
    void vacuumFreezeRelfrozenxidiIlerletirVeTumPageleriAllFrozenYapar() throws Exception {
        seedSessions(30_000, "now()");
        // XID tüket ki tablonun yaşı büyüsün
        for (int i = 0; i < 50; i++) {
            exec("SELECT txid_current()");
        }
        long ageBefore = queryLong("SELECT age(relfrozenxid) FROM pg_class WHERE oid = 'sessions'::regclass");
        assertThat(ageBefore).isGreaterThanOrEqualTo(50);

        exec("VACUUM (FREEZE) sessions");

        long ageAfter = queryLong("SELECT age(relfrozenxid) FROM pg_class WHERE oid = 'sessions'::regclass");
        assertThat(ageAfter).isLessThan(ageBefore);
        try (Connection c = DS.getConnection();
             PreparedStatement ps = c.prepareStatement(
                     "SELECT v.all_frozen, c.relpages FROM public.pg_visibility_map_summary('sessions') v, "
                             + "pg_class c WHERE c.oid = 'sessions'::regclass");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            assertThat(rs.getLong(1)).isEqualTo(rs.getLong(2)).isPositive();
        }
    }
}

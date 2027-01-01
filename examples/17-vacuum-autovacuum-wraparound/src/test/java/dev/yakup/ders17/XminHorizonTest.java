package dev.yakup.ders17;

import org.junit.jupiter.api.Test;

import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class XminHorizonTest extends PostgresTestBase {

    private final VacuumHealthDao dao = new VacuumHealthDao(DS);

    @Test
    void acikRepeatableReadTransactionVacuumunTemizlemesiniEngeller() throws Exception {
        seedSessions(10_000, "now()");
        exec("VACUUM sessions");

        Connection rapor = session();
        try (Statement st = rapor.createStatement()) {
            st.execute("SET TRANSACTION ISOLATION LEVEL REPEATABLE READ");
            st.executeQuery("SELECT count(*) FROM sessions").close();   // snapshot sabitlendi
        }
        long raporPid = queryLong(rapor, "SELECT pg_backend_pid()");

        exec("UPDATE sessions SET hits = hits + 1");                      // 10.000 dead tuple
        exec("VACUUM sessions");
        assertThat(queryLong("SELECT dead_tuple_count FROM public.pgstattuple('sessions')"))
                .as("horizon tutulurken dead tuple'lar silinemez")
                .isEqualTo(10_000);

        assertThat(dao.horizonHolders())
                .anySatisfy(h -> {
                    assertThat(h.source()).isEqualTo("backend");
                    assertThat(h.who()).isEqualTo(Long.toString(raporPid));
                    assertThat(h.detail()).contains("idle in transaction");
                });

        rapor.commit();
        exec("VACUUM sessions");
        assertThat(queryLong("SELECT dead_tuple_count FROM public.pgstattuple('sessions')")).isZero();
    }

    @Test
    void idleInTransactionTimeoutUnutulmusTransactioniOldurur() throws Exception {
        Connection unutulmus = session();
        try (Statement st = unutulmus.createStatement()) {
            st.execute("SET idle_in_transaction_session_timeout = '300ms'");
            st.executeQuery("SELECT 1").close();   // transaction açık, sonra "öğle yemeğine" gidiyor
        }
        long pid = queryLong(unutulmus, "SELECT pg_backend_pid()");
        Thread.sleep(1_000);

        assertThatThrownBy(() -> {
            try (Statement st = unutulmus.createStatement()) {
                st.executeQuery("SELECT 1").close();
            }
        }).isInstanceOf(SQLException.class)
          .satisfies(e -> assertThat(((SQLException) e).getSQLState()).isIn("25P03", "08006", "08003"));

        assertThat(queryLong("SELECT count(*) FROM pg_stat_activity WHERE pid = " + pid)).isZero();
        assertThat(dao.horizonHolders()).noneMatch(h -> h.who().equals(Long.toString(pid)));
    }
}

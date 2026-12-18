package dev.yakup.architect;

import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.postgresql.ds.PGSimpleDataSource;

import javax.sql.DataSource;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.Connection;
import java.sql.SQLException;
import java.sql.Statement;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;

import static org.junit.jupiter.api.Assertions.*;

/** kod/test.sh geçici bir primary + replica kaldırıp PRIMARY_URL ve REPLICA_URL'i verir. */
class ArchitectTest {

    static final DataSource PRIMARY = kaynak(System.getenv("PRIMARY_URL"), "uygulama");
    static final DataSource REPLIKA = kaynak(System.getenv("REPLICA_URL"), "uygulama");
    static final DataSource ADMIN = kaynak(System.getenv("PRIMARY_URL"), "postgres");
    static final DataSource REPLIKA_ADMIN = kaynak(System.getenv("REPLICA_URL"), "postgres");

    final Tx tx = new Tx(PRIMARY);
    final Siparisler siparisler = new Siparisler(tx);

    static DataSource kaynak(String url, String kullanici) {
        PGSimpleDataSource ds = new PGSimpleDataSource();
        ds.setURL(url);
        ds.setUser(kullanici);
        return ds;
    }

    @BeforeAll
    static void sema() throws Exception {
        sql(ADMIN, "DROP SCHEMA public CASCADE; CREATE SCHEMA public");
        sql(ADMIN, Files.readString(Path.of("src/main/resources/db/migration/V1__sema.sql")));
        sql(ADMIN, """
                DO $$ BEGIN CREATE ROLE uygulama LOGIN; EXCEPTION WHEN duplicate_object THEN NULL; END $$;
                GRANT USAGE ON SCHEMA public TO uygulama;
                GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO uygulama
                """);
    }

    @BeforeEach
    void temizle() throws SQLException {
        sql(ADMIN, "TRUNCATE siparis, outbox, inbox, olcum, urun RESTART IDENTITY");
        sql(ADMIN, "INSERT INTO urun (ad, fiyat, stok) VALUES ('kitap', 10, 100)");
    }

    @Test
    void esZamanliSatistaStokAsilmaz() throws Exception {
        List<Boolean> sonuc = paralel(16, 200, () -> {
            try {
                siparisler.ver(1, 1, 1, UUID.randomUUID());
                return true;
            } catch (Siparisler.StokYok e) {
                return false;
            }
        });
        assertEquals(100, sonuc.stream().filter(b -> b).count());
        assertEquals(0, tek("SELECT stok FROM urun WHERE id = 1"));
        assertEquals(100, tek("SELECT count(*) FROM siparis"));
        assertEquals(100, tek("SELECT count(*) FROM outbox"));   // reddedilen istek event bırakmadı
    }

    @Test
    void ayniIdempotencyKeyTekSiparisUretir() throws Exception {
        UUID anahtar = UUID.randomUUID();
        List<Siparisler.Sonuc> sonuc = paralel(16, 50, () -> siparisler.ver(1, 1, 1, anahtar));
        assertEquals(1, sonuc.stream().map(Siparisler.Sonuc::siparisId).distinct().count());
        assertEquals(1, sonuc.stream().filter(s -> !s.tekrarIstek()).count());
        assertEquals(99, tek("SELECT stok FROM urun WHERE id = 1"));
    }

    @Test
    void tenantlarBirbiriniGormez() throws SQLException {
        siparisler.ver(1, 1, 1, UUID.randomUUID());
        siparisler.ver(2, 1, 1, UUID.randomUUID());
        assertEquals(1, siparisler.listele(1, null, 10).satirlar().size());
        // WHERE'i unutan sorgu bile RLS sayesinde sızdırmaz; tenant ayarlanmamışsa hiç satır dönmez
        long ayarsiz = tx.calistir(con -> Siparisler.tekLong(con, "SELECT count(*) FROM siparis"));
        assertEquals(0, ayarsiz);
    }

    @Test
    void keysetHerSatiriBirKezGetirir() throws SQLException {
        for (int i = 0; i < 25; i++) {
            siparisler.ver(1, 1, 1, UUID.randomUUID());
        }
        Set<Long> gorulen = new HashSet<>();
        Siparisler.Imlec imlec = null;
        int sayfa = 0;
        do {
            Siparisler.Sayfa s = siparisler.listele(1, imlec, 10);
            s.satirlar().forEach(x -> assertTrue(gorulen.add(x.id()), "tekrar eden satır"));
            if (sayfa++ == 0) {
                siparisler.ver(1, 1, 1, UUID.randomUUID());      // araya yeni kayıt girse de sayfalar kaymaz
            }
            imlec = s.sonraki();
        } while (imlec != null);
        assertEquals(3, sayfa);
        assertEquals(25, gorulen.size());
    }

    @Test
    void relayHataAlirsaEventKaybolmazInboxTekrariEler() throws Exception {
        for (int i = 0; i < 30; i++) {
            siparisler.ver(1, 1, 1, UUID.randomUUID());
        }
        OutboxRelay bozuk = new OutboxRelay(tx, e -> { throw new IllegalStateException("Kafka yok"); });
        assertThrows(IllegalStateException.class, () -> bozuk.birTur(10));
        assertEquals(30, tek("SELECT count(*) FROM outbox WHERE yayinlandi IS NULL"));

        List<OutboxRelay.Event> giden = java.util.Collections.synchronizedList(new ArrayList<>());
        OutboxRelay relay = new OutboxRelay(tx, giden::addAll);
        paralel(4, 12, () -> relay.birTur(5));
        assertEquals(30, giden.size());
        assertEquals(30, giden.stream().map(OutboxRelay.Event::id).distinct().count());

        Inbox inbox = new Inbox(tx, "stok-raporu");
        Tx.Is<?> is = con -> Siparisler.tekLong(con, "INSERT INTO olcum (id) VALUES (1) RETURNING id");
        assertTrue(inbox.isle(giden.getFirst().id(), is));
        assertFalse(inbox.isle(giden.getFirst().id(), is));
        assertEquals(1, tek("SELECT count(*) FROM olcum"));
    }

    @Test
    void serializableTekrarDenemeyleDogruSonucVerir() throws Exception {
        paralel(8, 80, () -> tx.tekrarli(Connection.TRANSACTION_SERIALIZABLE, 100, con -> {
            long stok = Siparisler.tekLong(con, "SELECT stok FROM urun WHERE id = 1");
            return Siparisler.tekLong(con, "UPDATE urun SET stok = ? WHERE id = 1 RETURNING stok", (int) stok - 1);
        }));
        assertEquals(20, tek("SELECT stok FROM urun WHERE id = 1"));
    }

    @Test
    void replikaGerideyseOkumaPrimaryyeGider() throws Exception {
        OkumaYonlendirici y = new OkumaYonlendirici(PRIMARY, REPLIKA);
        sql(REPLIKA_ADMIN, "SELECT pg_wal_replay_pause()");
        try {
            siparisler.ver(1, 1, 1, UUID.randomUUID());
            String lsn = y.yazmaKonumu();
            assertSame(PRIMARY, y.okumaKaynagi(lsn));
            assertSame(REPLIKA, y.okumaKaynagi(null));
            sql(REPLIKA_ADMIN, "SELECT pg_wal_replay_resume()");
            for (int i = 0; i < 100 && y.okumaKaynagi(lsn) != REPLIKA; i++) {
                Thread.sleep(50);
            }
            assertSame(REPLIKA, y.okumaKaynagi(lsn));
        } finally {
            sql(REPLIKA_ADMIN, "SELECT pg_wal_replay_resume()");
        }
    }

    @Test
    void topluYazmaKarsilastirmasi() throws Exception {
        int n = 50_000;
        DataSource rewrite = kaynak(System.getenv("PRIMARY_URL") + "?reWriteBatchedInserts=true", "uygulama");
        olc("satır satır", PRIMARY, con -> TopluYazma.satirSatir(con, n));
        olc("batch 1000", PRIMARY, con -> TopluYazma.batch(con, n, 1000));
        olc("batch 1000 + reWriteBatchedInserts", rewrite, con -> TopluYazma.batch(con, n, 1000));
        olc("COPY", PRIMARY, con -> TopluYazma.copy(con, n));
        assertEquals(4L * n, tek("SELECT count(*) FROM olcum"));
    }

    interface Yaz {
        void yaz(Connection con) throws Exception;
    }

    private static void olc(String ad, DataSource ds, Yaz is) throws Exception {
        try (Connection con = ds.getConnection()) {
            con.setAutoCommit(false);
            long t = System.nanoTime();
            is.yaz(con);
            con.commit();
            System.out.printf("%-36s %6d ms%n", ad, (System.nanoTime() - t) / 1_000_000);
        }
    }

    private static <T> List<T> paralel(int thread, int kez, Callable<T> is) throws Exception {
        try (ExecutorService ex = Executors.newFixedThreadPool(thread)) {
            List<Future<T>> f = new ArrayList<>();
            for (int i = 0; i < kez; i++) {
                f.add(ex.submit(is));
            }
            List<T> sonuc = new ArrayList<>();
            for (Future<T> x : f) {
                sonuc.add(x.get());
            }
            return sonuc;
        }
    }

    private static long tek(String sorgu) throws SQLException {
        try (Connection con = ADMIN.getConnection()) {
            return Siparisler.tekLong(con, sorgu);
        }
    }

    private static void sql(DataSource ds, String komut) throws SQLException {
        try (Connection con = ds.getConnection(); Statement st = con.createStatement()) {
            st.execute(komut);
        }
    }
}

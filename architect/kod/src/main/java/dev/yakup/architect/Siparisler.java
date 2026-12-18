package dev.yakup.architect;

import java.math.BigDecimal;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

/** Sipariş alma: idempotency + atomik stok + outbox, hepsi tek kısa transaction'da. */
public final class Siparisler {

    public static final class StokYok extends RuntimeException {
        private static final long serialVersionUID = 1L;

        public StokYok(long urunId) {
            super("Stok yetersiz: urun " + urunId);
        }
    }

    public record Sonuc(long siparisId, boolean tekrarIstek) {
    }

    public record Satir(long id, BigDecimal tutar, OffsetDateTime olusturma) {
    }

    public record Imlec(OffsetDateTime olusturma, long id) {
    }

    public record Sayfa(List<Satir> satirlar, Imlec sonraki) {
    }

    private final Tx tx;

    public Siparisler(Tx tx) {
        this.tx = tx;
    }

    public Sonuc ver(int tenantId, long urunId, int adet, UUID idempotencyKey) throws SQLException {
        return tx.calistir(con -> {
            tenantAyarla(con, tenantId);
            // 1) Önce anahtarı al. Aynı anahtarla eşzamanlı ikinci istek burada ilkinin commit'ini bekler.
            Long yeni = tekLong(con, """
                    WITH u AS (SELECT fiyat FROM urun WHERE id = ?)
                    INSERT INTO siparis (tenant_id, urun_id, adet, tutar, idempotency_key)
                    SELECT ?, ?, ?, u.fiyat * ?, ? FROM u
                    ON CONFLICT (tenant_id, idempotency_key) DO NOTHING
                    RETURNING id
                    """, urunId, tenantId, urunId, adet, adet, idempotencyKey);
            if (yeni == null) {
                Long eski = tekLong(con, "SELECT id FROM siparis WHERE tenant_id = ? AND idempotency_key = ?",
                        tenantId, idempotencyKey);
                if (eski == null) {
                    throw new IllegalArgumentException("Ürün yok: " + urunId);
                }
                return new Sonuc(eski, true);
            }
            // 2) Kontrol ve azaltma tek ifadede: yarış penceresi yok. Sıcak satır mümkün olduğunca geç kilitlenir.
            if (tekLong(con, "UPDATE urun SET stok = stok - ? WHERE id = ? AND stok >= ? RETURNING id",
                    adet, urunId, adet) == null) {
                throw new StokYok(urunId);          // rollback: sipariş de, anahtar da geri alınır
            }
            tekLong(con, """
                    INSERT INTO outbox (aggregate_type, aggregate_id, type, payload)
                    VALUES ('siparis', ?::text, 'SiparisVerildi', jsonb_build_object('siparisId', ?::bigint, 'adet', ?::int))
                    RETURNING id
                    """, yeni, yeni, adet);
            return new Sonuc(yeni, false);
        });
    }

    /** Keyset pagination: sayfa numarası yok, son satırın (olusturma, id) değeri imleçtir. */
    public Sayfa listele(int tenantId, Imlec imlec, int boyut) throws SQLException {
        return tx.calistir(con -> {
            tenantAyarla(con, tenantId);
            String kosul = imlec == null ? "" : " AND (olusturma, id) < (?, ?)";
            try (PreparedStatement ps = con.prepareStatement(
                    "SELECT id, tutar, olusturma FROM siparis WHERE tenant_id = ?" + kosul
                            + " ORDER BY olusturma DESC, id DESC LIMIT ?")) {
                int i = 1;
                ps.setInt(i++, tenantId);
                if (imlec != null) {
                    ps.setObject(i++, imlec.olusturma());
                    ps.setLong(i++, imlec.id());
                }
                ps.setInt(i, boyut + 1);            // bir fazla iste: sonraki sayfa var mı?
                List<Satir> satirlar = new ArrayList<>();
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        satirlar.add(new Satir(rs.getLong(1), rs.getBigDecimal(2), rs.getObject(3, OffsetDateTime.class)));
                    }
                }
                if (satirlar.size() <= boyut) {
                    return new Sayfa(satirlar, null);
                }
                satirlar.removeLast();
                Satir son = satirlar.getLast();
                return new Sayfa(satirlar, new Imlec(son.olusturma(), son.id()));
            }
        });
    }

    /** SET LOCAL karşılığı: commit/rollback ile silinir, havuzdaki bir sonraki isteğe sızmaz. */
    static void tenantAyarla(Connection con, int tenantId) throws SQLException {
        try (PreparedStatement ps = con.prepareStatement("SELECT set_config('app.tenant_id', ?, true)")) {
            ps.setString(1, Integer.toString(tenantId));
            ps.execute();
        }
    }

    static Long tekLong(Connection con, String sql, Object... parametreler) throws SQLException {
        try (PreparedStatement ps = con.prepareStatement(sql)) {
            for (int i = 0; i < parametreler.length; i++) {
                ps.setObject(i + 1, parametreler[i]);
            }
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? rs.getLong(1) : null;
            }
        }
    }
}

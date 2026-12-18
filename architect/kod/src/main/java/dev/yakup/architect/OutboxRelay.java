package dev.yakup.architect;

import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.util.ArrayList;
import java.util.List;

/**
 * Debezium yoksa polling relay. "id > son_okunan" YERİNE "yayinlandi IS NULL" kullanır: geç commit olan event kaybolmaz.
 * Teslimat en az bir kezdir. Birden çok relay aynı anda çalışırsa aynı aggregate'in sırası BOZULABİLİR;
 * sıra şartsa tek relay çalıştır ya da aggregate_id hash'ine göre böl.
 */
public final class OutboxRelay {

    public record Event(long id, String key, String type, String payload) {
    }

    @FunctionalInterface
    public interface Yayinci {
        void yayinla(List<Event> eventler);
    }

    private final Tx tx;
    private final Yayinci yayinci;

    public OutboxRelay(Tx tx, Yayinci yayinci) {
        this.tx = tx;
        this.yayinci = yayinci;
    }

    public int birTur(int partiBoyu) throws SQLException {
        return tx.calistir(con -> {
            List<Event> parti = new ArrayList<>();
            try (PreparedStatement ps = con.prepareStatement("""
                    SELECT id, aggregate_id, type, payload FROM outbox
                    WHERE yayinlandi IS NULL ORDER BY id LIMIT ? FOR UPDATE SKIP LOCKED
                    """)) {
                ps.setInt(1, partiBoyu);
                try (ResultSet rs = ps.executeQuery()) {
                    while (rs.next()) {
                        parti.add(new Event(rs.getLong(1), rs.getString(2), rs.getString(3), rs.getString(4)));
                    }
                }
            }
            if (parti.isEmpty()) {
                return 0;
            }
            yayinci.yayinla(parti);                 // hata fırlatırsa rollback: event'ler tekrar denenir
            try (PreparedStatement ps = con.prepareStatement("UPDATE outbox SET yayinlandi = now() WHERE id = ANY (?)")) {
                ps.setArray(1, con.createArrayOf("bigint", parti.stream().map(Event::id).toArray()));
                ps.executeUpdate();
            }
            return parti.size();
        });
    }
}

package dev.yakup.ders17;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/**
 * HOT dostu "touch": sadece index'siz kolonları günceller ve gerekmedikçe hiç yazmaz.
 * HOT için PostgreSQL, index'li kolonların DEĞERİ değişti mi diye bakar (SET listesinde olmaları tek başına engel değildir).
 * JPA'da karşılığı: entity'yi her istekte "kirletme" (dirty checking değişmeyen entity için UPDATE atmaz),
 * sıcak sayaç/last_seen güncellemelerini koşullu native/JdbcTemplate UPDATE ile yap, updated_at gibi her seferinde
 * değişen kolonları index'leme.
 */
public class SessionDao {

    private final DataSource dataSource;

    public SessionDao(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    /**
     * last_seen'i en fazla dakikada bir yazar: aynı dakikada gelen 100 istek 100 dead tuple üretmez.
     * @return güncellendiyse true
     */
    public boolean touch(String token) {
        String sql = """
                UPDATE sessions SET last_seen = now(), hits = hits + 1
                WHERE token = ? AND last_seen < now() - interval '1 minute'
                """;
        try (Connection c = dataSource.getConnection();
             PreparedStatement ps = c.prepareStatement(sql)) {
            ps.setString(1, token);
            return ps.executeUpdate() == 1;
        } catch (SQLException e) {
            throw new IllegalStateException("touch başarısız", e);
        }
    }
}

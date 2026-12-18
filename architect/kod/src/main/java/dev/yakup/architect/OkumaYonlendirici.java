package dev.yakup.architect;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;

/**
 * "Kendi yazdığını oku" garantili replica okuması. Yazan istek LSN'i alır (cookie, header, session),
 * sonraki okuma replika o noktaya geldiyse replikadan, gelmediyse primary'den yapılır.
 */
public final class OkumaYonlendirici {

    private final DataSource primary;
    private final DataSource replika;

    public OkumaYonlendirici(DataSource primary, DataSource replika) {
        this.primary = primary;
        this.replika = replika;
    }

    /** Yazma commit olduktan SONRA çağrılmalı. */
    public String yazmaKonumu() throws SQLException {
        try (Connection con = primary.getConnection();
             PreparedStatement ps = con.prepareStatement("SELECT pg_current_wal_insert_lsn()::text");
             ResultSet rs = ps.executeQuery()) {
            rs.next();
            return rs.getString(1);
        }
    }

    public DataSource okumaKaynagi(String enAzLsn) {
        if (enAzLsn == null) {
            return replika;
        }
        try (Connection con = replika.getConnection();
             PreparedStatement ps = con.prepareStatement("SELECT coalesce(pg_last_wal_replay_lsn() >= ?::pg_lsn, false)")) {
            ps.setString(1, enAzLsn);
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return rs.getBoolean(1) ? replika : primary;
            }
        } catch (SQLException replikaYok) {
            return primary;                          // replika düştüyse okuma durmasın; primary kapasitesini buna göre planla
        }
    }
}

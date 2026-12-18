package dev.yakup.architect;

import org.postgresql.PGConnection;

import java.io.IOException;
import java.io.StringReader;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.SQLException;

/** Aynı n satır, dört yöntem. Her metot commit etmez; transaction sınırı çağırana aittir. */
public final class TopluYazma {

    private static final String SQL = "INSERT INTO olcum (id, cihaz, deger, ts) VALUES (?, ?, ?, now())";

    private TopluYazma() {
    }

    public static void satirSatir(Connection con, int n) throws SQLException {
        try (PreparedStatement ps = con.prepareStatement(SQL)) {
            for (int i = 0; i < n; i++) {
                doldur(ps, i);
                ps.executeUpdate();                  // n ağ turu
            }
        }
    }

    /** URL'de reWriteBatchedInserts=true varsa sürücü çok satırlı INSERT'e çevirir. */
    public static void batch(Connection con, int n, int parti) throws SQLException {
        try (PreparedStatement ps = con.prepareStatement(SQL)) {
            for (int i = 0; i < n; i++) {
                doldur(ps, i);
                ps.addBatch();
                if ((i + 1) % parti == 0) {
                    ps.executeBatch();
                }
            }
            ps.executeBatch();
        }
    }

    public static void copy(Connection con, int n) throws SQLException, IOException {
        StringBuilder sb = new StringBuilder(n * 40);
        for (int i = 0; i < n; i++) {
            sb.append(i).append(',').append(i % 100).append(',').append(i * 0.5).append(",2026-12-18T00:00:00Z\n");
        }
        con.unwrap(PGConnection.class).getCopyAPI()
                .copyIn("COPY olcum (id, cihaz, deger, ts) FROM STDIN WITH (FORMAT csv)", new StringReader(sb.toString()));
    }

    private static void doldur(PreparedStatement ps, int i) throws SQLException {
        ps.setLong(1, i);
        ps.setInt(2, i % 100);
        ps.setDouble(3, i * 0.5);
    }
}

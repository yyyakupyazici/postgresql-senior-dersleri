package dev.yakup.ders14;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.ResultSet;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Duration;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Aylık RANGE partition'lı bir tablonun operasyonları, düz JDBC ile.
 *
 * <ul>
 *   <li>{@link #createMonthViaAttach}: yeni ay = ayrı tablo + ATTACH. Parent'ta SHARE UPDATE EXCLUSIVE
 *       (okuma/yazma beklemez). {@code CREATE TABLE ... PARTITION OF} ise ACCESS EXCLUSIVE ister.</li>
 *   <li>{@link #detachConcurrently}: retention için. Autocommit bağlantıda çalışır, yarıda kalırsa
 *       "detach pending" bırakır; {@link #finalizePendingDetaches} temizler.</li>
 *   <li>{@link #rolloutIndex}: dolu partition'lı tabloya yazmaları durdurmadan index:
 *       {@code ON ONLY} + her partition'da {@code CONCURRENTLY} + {@code ATTACH}. İdempotent, yarıda kalırsa
 *       tekrar çağrılır.</li>
 * </ul>
 *
 * Bütün session ayarları ({@code lock_timeout}, {@code statement_timeout}) bağlantı havuza dönmeden
 * {@code RESET} edilir: aksi halde havuzdaki bağlantı, sonraki rastgele bir HTTP isteğine 5 dakikalık
 * statement_timeout ile gider.
 */
public final class PartitionOps {

    /** Kod tarafından üretilen tablo adı kalıbı: events_2027_01. DDL'e giden her ad bu kontrolden geçer. */
    private static final Pattern IDENT = Pattern.compile("[a-z_][a-z0-9_]{0,62}");
    private static final DateTimeFormatter BOUND = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ssXXX");
    private static final DateTimeFormatter SUFFIX = DateTimeFormatter.ofPattern("yyyy_MM");

    private final DataSource dataSource;
    private final String schema;
    private final Duration lockTimeout;

    public PartitionOps(DataSource dataSource, String schema, Duration lockTimeout) {
        this.dataSource = dataSource;
        this.schema = ident(schema);
        this.lockTimeout = lockTimeout;
    }

    // ---------------------------------------------------------------- ay açma

    public static String partitionName(String parent, YearMonth month) {
        return ident(parent) + "_" + month.format(SUFFIX);
    }

    /**
     * Ayı ayrı tablo olarak açıp ATTACH eder. İdempotent; birden fazla pod aynı anda çağırabilir.
     *
     * @return true: yeni açıldı, false: zaten vardı
     * @throws SQLException 55P03 (lock_not_available): lock_timeout doldu, sonra tekrar dene
     */
    public boolean createMonthViaAttach(String parent, YearMonth month) throws SQLException {
        String p = ident(parent);
        String name = partitionName(p, month);
        try (Connection c = dataSource.getConnection()) {
            boolean autoCommit = c.getAutoCommit();
            c.setAutoCommit(false);
            try (Statement st = c.createStatement()) {
                st.execute("SET LOCAL lock_timeout = '" + lockTimeout.toMillis() + "ms'");
                advisoryXactLock(c, "partition-ops:" + p);
                if (tableExists(c, name)) {
                    c.rollback();
                    return false;
                }
                // Boş tablo: tarama da index kurulumu da anlık. Parent'ta sadece SHARE UPDATE EXCLUSIVE.
                st.execute("CREATE TABLE %s.%s (LIKE %s.%s INCLUDING DEFAULTS INCLUDING CONSTRAINTS)"
                        .formatted(schema, name, schema, p));
                st.execute("ALTER TABLE %s.%s ATTACH PARTITION %s.%s FOR VALUES FROM ('%s') TO ('%s')"
                        .formatted(schema, p, schema, name, from(month), from(month.plusMonths(1))));
                c.commit();
                return true;
            } catch (SQLException e) {
                c.rollback();
                throw e;
            } finally {
                c.setAutoCommit(autoCommit);
            }
        }
    }

    /** Bugünden itibaren kaç ay kesintisiz hazır? (alarm metriği: < 2 ise uyar) */
    public int monthsCovered(String parent, YearMonth current) throws SQLException {
        List<String> names = partitions(parent).stream().map(Partition::name).toList();
        int n = 0;
        while (names.contains(partitionName(parent, current.plusMonths(n)))) {
            n++;
        }
        return n;
    }

    // ---------------------------------------------------------------- retention

    public enum DetachResult { DETACHED, PENDING, NOT_A_PARTITION }

    /**
     * {@code DETACH PARTITION ... CONCURRENTLY}. Transaction içinde çalışamaz: bağlantı autocommit olmalı.
     * İlk aşama parent'ta SHARE UPDATE EXCLUSIVE alır (okuma/yazma devam), ikinci aşama partition'ı kullanan
     * eski snapshot'ların bitmesini bekler. {@code maxWait} dolarsa işlem iptal olur ve partition
     * "detach pending" kalır: yeni sorgular onu görmez, insert'ler "no partition" hatası alır,
     * o parent'ta başka DETACH yapılamaz. {@link #finalizePendingDetaches} ile tamamla.
     */
    public DetachResult detachConcurrently(String parent, String partition, Duration maxWait) throws SQLException {
        String p = ident(parent);
        String part = ident(partition);
        try (Connection c = dataSource.getConnection()) {
            if (!c.getAutoCommit()) {
                throw new IllegalStateException("DETACH CONCURRENTLY autocommit bağlantı ister (@Transactional içinde çağırma)");
            }
            Optional<Partition> current = partitions(c, p).stream().filter(x -> x.name().equals(part)).findFirst();
            if (current.isEmpty()) {
                return DetachResult.NOT_A_PARTITION;
            }
            if (current.get().detachPending()) {
                finalizeDetach(c, p, part, maxWait);
                return DetachResult.DETACHED;
            }
            try (Statement st = c.createStatement()) {
                st.execute("SET lock_timeout = '" + lockTimeout.toMillis() + "ms'");
                st.execute("SET statement_timeout = '" + maxWait.toMillis() + "ms'");
                st.execute("ALTER TABLE %s.%s DETACH PARTITION %s.%s CONCURRENTLY".formatted(schema, p, schema, part));
                return DetachResult.DETACHED;
            } catch (SQLException e) {
                if (isDetachPending(c, part)) {
                    return DetachResult.PENDING;      // ilk aşama commit oldu, ikinci aşama iptal
                }
                throw e;                              // hiçbir şey değişmedi (ör. lock_timeout ilk aşamada)
            } finally {
                resetSession(c);
            }
        }
    }

    /** Yarıda kalmış DETACH CONCURRENTLY'leri tamamlar. Açılışta ve her bakım turunda çağır. */
    public List<String> finalizePendingDetaches(String parent, Duration maxWait) throws SQLException {
        String p = ident(parent);
        List<String> done = new ArrayList<>();
        try (Connection c = dataSource.getConnection()) {
            for (Partition x : partitions(c, p)) {
                if (x.detachPending()) {
                    finalizeDetach(c, p, x.name(), maxWait);
                    done.add(x.name());
                }
            }
        }
        return done;
    }

    /**
     * {@code keepFrom} ayından eski aylık partition'ları ayırır ve siler. Prod'da DROP'tan önce arşivle
     * (pg_dump -t, COPY TO, ya da tabloyu archive şemasına taşı).
     */
    public List<String> dropMonthsBefore(String parent, YearMonth keepFrom, Duration maxWait) throws SQLException {
        String p = ident(parent);
        List<String> dropped = new ArrayList<>();
        finalizePendingDetaches(p, maxWait);
        for (Partition x : partitions(p)) {
            Optional<YearMonth> m = monthOf(p, x.name());
            if (m.isEmpty() || !m.get().isBefore(keepFrom)) {
                continue;
            }
            if (detachConcurrently(p, x.name(), maxWait) != DetachResult.DETACHED) {
                break;                                 // pending kaldı: sonraki turda finalize + devam
            }
            try (Connection c = dataSource.getConnection(); Statement st = c.createStatement()) {
                st.execute("SET lock_timeout = '" + lockTimeout.toMillis() + "ms'");
                try {
                    st.execute("DROP TABLE %s.%s".formatted(schema, x.name()));   // artık kimse kullanmıyor
                } finally {
                    resetSession(c);
                }
            }
            dropped.add(x.name());
        }
        return dropped;
    }

    // ---------------------------------------------------------------- index rollout

    public record RolloutResult(boolean parentValid, int attached, List<String> failed) { }

    /**
     * Partition'lı tabloya yazmaları durdurmadan index ekler. Parent index: {@code <parent>_<suffix>_idx},
     * partition index'leri: {@code <partition>_<suffix>_idx}. Tekrar çağrılabilir: bağlı olanları atlar,
     * yarıda kalmış INVALID index'leri silip yeniden kurar.
     *
     * @param columns kod içinden gelen sabit kolon listesi, ör. "event_type, created_at" (kullanıcı girdisi değil)
     */
    public RolloutResult rolloutIndex(String parent, String suffix, String columns, boolean unique) throws SQLException {
        String p = ident(parent);
        String parentIdx = ident(p + "_" + suffix + "_idx");
        if (!columns.matches("[a-z0-9_, ]+")) {
            throw new IllegalArgumentException("kolon listesi: " + columns);
        }
        String kind = unique ? "UNIQUE INDEX" : "INDEX";
        List<String> failed = new ArrayList<>();
        int attached = 0;
        try (Connection c = dataSource.getConnection()) {
            if (!c.getAutoCommit()) {
                throw new IllegalStateException("CREATE INDEX CONCURRENTLY autocommit bağlantı ister");
            }
            try (Statement st = c.createStatement()) {
                st.execute("SET lock_timeout = '" + lockTimeout.toMillis() + "ms'");
                // 1) Parent'ta kabuk index: sadece katalog, indisvalid = false
                st.execute("CREATE %s IF NOT EXISTS %s ON ONLY %s.%s (%s)".formatted(kind, parentIdx, schema, p, columns));
                for (Partition x : partitions(c, p)) {
                    if (x.detachPending()) {
                        continue;
                    }
                    String childIdx = ident(x.name() + "_" + suffix + "_idx");
                    if (isAttachedTo(c, childIdx, parentIdx)) {
                        attached++;
                        continue;
                    }
                    Optional<Boolean> valid = indexValid(c, childIdx);
                    if (valid.isPresent() && !valid.get()) {
                        st.execute("DROP INDEX CONCURRENTLY IF EXISTS %s.%s".formatted(schema, childIdx));
                    }
                    try {
                        // 2) Her partition'da CONCURRENTLY: o partition'a yazmalar devam eder
                        st.execute("CREATE %s CONCURRENTLY IF NOT EXISTS %s ON %s.%s (%s)"
                                .formatted(kind, childIdx, schema, x.name(), columns));
                        // 3) Bağla. Son partition bağlandığında parent index kendiliğinden geçerli olur.
                        st.execute("ALTER INDEX %s.%s ATTACH PARTITION %s.%s".formatted(schema, parentIdx, schema, childIdx));
                        attached++;
                    } catch (SQLException e) {
                        // CONCURRENTLY başarısız olunca geride INVALID index kalır: hemen temizle
                        st.execute("DROP INDEX CONCURRENTLY IF EXISTS %s.%s".formatted(schema, childIdx));
                        failed.add(x.name() + ": " + e.getMessage().lines().findFirst().orElse(""));
                    }
                }
            } finally {
                resetSession(c);
            }
            return new RolloutResult(indexValid(c, parentIdx).orElse(false), attached, failed);
        }
    }

    /** Şemadaki geçersiz index sayısı (alarm: rollout sonrası 0 olmalı). */
    public int invalidIndexCount() throws SQLException {
        try (Connection c = dataSource.getConnection();
             PreparedStatement ps = c.prepareStatement("""
                     SELECT count(*) FROM pg_index i JOIN pg_class x ON x.oid = i.indexrelid
                     WHERE x.relnamespace = ?::regnamespace AND NOT i.indisvalid""")) {
            ps.setString(1, schema);
            try (ResultSet rs = ps.executeQuery()) {
                rs.next();
                return rs.getInt(1);
            }
        }
    }

    // ---------------------------------------------------------------- katalog

    public record Partition(String name, String bound, boolean detachPending) { }

    public List<Partition> partitions(String parent) throws SQLException {
        try (Connection c = dataSource.getConnection()) {
            return partitions(c, ident(parent));
        }
    }

    private List<Partition> partitions(Connection c, String parent) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                SELECT ch.relname, pg_get_expr(ch.relpartbound, ch.oid), h.inhdetachpending
                FROM pg_inherits h
                JOIN pg_class ch ON ch.oid = h.inhrelid
                JOIN pg_class pa ON pa.oid = h.inhparent
                WHERE pa.relname = ? AND pa.relnamespace = ?::regnamespace
                ORDER BY ch.relname""")) {
            ps.setString(1, parent);
            ps.setString(2, schema);
            List<Partition> out = new ArrayList<>();
            try (ResultSet rs = ps.executeQuery()) {
                while (rs.next()) {
                    out.add(new Partition(rs.getString(1), rs.getString(2), rs.getBoolean(3)));
                }
            }
            return out;
        }
    }

    private void finalizeDetach(Connection c, String parent, String part, Duration maxWait) throws SQLException {
        try (Statement st = c.createStatement()) {
            st.execute("SET statement_timeout = '" + maxWait.toMillis() + "ms'");
            st.execute("ALTER TABLE %s.%s DETACH PARTITION %s.%s FINALIZE".formatted(schema, parent, schema, part));
        } finally {
            resetSession(c);
        }
    }

    private boolean isDetachPending(Connection c, String part) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                SELECT h.inhdetachpending FROM pg_inherits h JOIN pg_class ch ON ch.oid = h.inhrelid
                WHERE ch.relname = ? AND ch.relnamespace = ?::regnamespace""")) {
            ps.setString(1, part);
            ps.setString(2, schema);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() && rs.getBoolean(1);
            }
        }
    }

    private boolean isAttachedTo(Connection c, String childIdx, String parentIdx) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                SELECT 1 FROM pg_inherits h
                JOIN pg_class ch ON ch.oid = h.inhrelid
                JOIN pg_class pa ON pa.oid = h.inhparent
                WHERE ch.relname = ? AND pa.relname = ? AND ch.relnamespace = ?::regnamespace""")) {
            ps.setString(1, childIdx);
            ps.setString(2, parentIdx);
            ps.setString(3, schema);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next();
            }
        }
    }

    private Optional<Boolean> indexValid(Connection c, String index) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("""
                SELECT i.indisvalid FROM pg_index i JOIN pg_class x ON x.oid = i.indexrelid
                WHERE x.relname = ? AND x.relnamespace = ?::regnamespace""")) {
            ps.setString(1, index);
            ps.setString(2, schema);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next() ? Optional.of(rs.getBoolean(1)) : Optional.empty();
            }
        }
    }

    private boolean tableExists(Connection c, String name) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement(
                "SELECT 1 FROM pg_class WHERE relname = ? AND relnamespace = ?::regnamespace")) {
            ps.setString(1, name);
            ps.setString(2, schema);
            try (ResultSet rs = ps.executeQuery()) {
                return rs.next();
            }
        }
    }

    private static void advisoryXactLock(Connection c, String key) throws SQLException {
        try (PreparedStatement ps = c.prepareStatement("SELECT pg_advisory_xact_lock(hashtext(?))")) {
            ps.setString(1, key);
            ps.execute();
        }
    }

    private static void resetSession(Connection c) throws SQLException {
        if (c.getAutoCommit()) {
            try (Statement st = c.createStatement()) {
                st.execute("RESET lock_timeout");
                st.execute("RESET statement_timeout");
            }
        }
    }

    private static Optional<YearMonth> monthOf(String parent, String partition) {
        Matcher m = Pattern.compile(Pattern.quote(parent) + "_(\\d{4})_(\\d{2})").matcher(partition);
        return m.matches()
                ? Optional.of(YearMonth.of(Integer.parseInt(m.group(1)), Integer.parseInt(m.group(2))))
                : Optional.empty();
    }

    private static String from(YearMonth month) {
        return month.atDay(1).atStartOfDay().atOffset(ZoneOffset.UTC).format(BOUND);
    }

    private static String ident(String name) {
        if (!IDENT.matcher(name).matches()) {
            throw new IllegalArgumentException("geçersiz tanımlayıcı: " + name);
        }
        return name;
    }
}

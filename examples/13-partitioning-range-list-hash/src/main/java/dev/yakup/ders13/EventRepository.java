package dev.yakup.ders13;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.stereotype.Repository;

import java.time.OffsetDateTime;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Optional;

/**
 * Partition'lı {@code events} tablosu için sorgular. Kural: her sorgu partition key'i (created_at)
 * <b>kolona dokunmadan</b>, timestamptz parametreyle ve yarı açık aralıkla taşır.
 *
 * <ul>
 *   <li>Parametreler {@link OffsetDateTime} (UTC). {@code LocalDateTime} gönderirsen sunucu onu
 *       {@code timestamp without time zone} olarak alır; karşılaştırma oturumun TimeZone'una göre
 *       yapılır (sonuç JVM/oturum ayarına bağlı olur) ve plan-time pruning kaybolur.</li>
 *   <li>{@code to_char(created_at, ...)}, {@code created_at::date}, {@code date_trunc(...)} yok: pruning'i öldürür.</li>
 * </ul>
 */
@Repository
public class EventRepository {

    static final String INSERT_SQL = """
            INSERT INTO events (created_at, customer_id, event_type, payload)
            VALUES (?, ?, ?, ?)
            RETURNING id
            """;

    static final String FIND_BY_KEY_SQL = """
            SELECT id, created_at, customer_id, event_type, payload
            FROM events
            WHERE id = ? AND created_at = ?
            """;

    /** Sadece id ile arama: bütün partition'ların PK index'ine bakar. Anti-pattern; testte kıyas için var. */
    static final String FIND_BY_ID_ONLY_SQL = """
            SELECT id, created_at, customer_id, event_type, payload
            FROM events
            WHERE id = ?
            """;

    static final String COUNT_BY_TYPE_IN_RANGE_SQL = """
            SELECT count(*)
            FROM events
            WHERE event_type = ? AND created_at >= ? AND created_at < ?
            """;

    static final String RECENT_BY_CUSTOMER_SQL = """
            SELECT id, created_at, customer_id, event_type, payload
            FROM events
            WHERE customer_id = ? AND created_at >= ?
            ORDER BY created_at DESC
            LIMIT ?
            """;

    private static final RowMapper<Event> MAPPER = (rs, i) -> new Event(
            rs.getLong("id"),
            rs.getObject("created_at", OffsetDateTime.class),
            rs.getLong("customer_id"),
            rs.getString("event_type"),
            rs.getString("payload"));

    private final JdbcTemplate jdbc;

    public EventRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public Event insert(OffsetDateTime createdAt, long customerId, String eventType, String payload) {
        OffsetDateTime utc = createdAt.withOffsetSameInstant(ZoneOffset.UTC);
        Long id = jdbc.queryForObject(INSERT_SQL, Long.class, utc, customerId, eventType, payload);
        return new Event(id, utc, customerId, eventType, payload);
    }

    public Optional<Event> findByKey(Event.Key key) {
        return jdbc.query(FIND_BY_KEY_SQL, MAPPER, key.id(), key.createdAt()).stream().findFirst();
    }

    /** @deprecated partition key'siz lookup; sadece kıyas ve geçiş dönemi için. */
    @Deprecated
    public Optional<Event> findByIdOnly(long id) {
        return jdbc.query(FIND_BY_ID_ONLY_SQL, MAPPER, id).stream().findFirst();
    }

    public long countByTypeInMonth(String eventType, YearMonth month) {
        Long n = jdbc.queryForObject(COUNT_BY_TYPE_IN_RANGE_SQL, Long.class,
                eventType, MonthlyPartitions.from(month), MonthlyPartitions.to(month));
        return n == null ? 0 : n;
    }

    /** "Son X gün" ekranı: alt sınır Java'da hesaplanır, partition key filtresi her zaman var. */
    public List<Event> recentByCustomer(long customerId, OffsetDateTime since, int limit) {
        return jdbc.query(RECENT_BY_CUSTOMER_SQL, MAPPER, customerId,
                since.withOffsetSameInstant(ZoneOffset.UTC), limit);
    }
}

package dev.yakup.ders13;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DataIntegrityViolationException;

import java.time.OffsetDateTime;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class EventRepositoryTest extends PostgresTestBase {

    @Autowired EventRepository repository;

    @Test
    void insert_dogruPartitionaGider_veKeyIleBulunur() {
        Event e = repository.insert(OffsetDateTime.parse("2027-01-15T10:00:00+03:00"), 777, "order", "{}");

        assertThat(e.createdAt()).isEqualTo(OffsetDateTime.parse("2027-01-15T07:00:00Z"));
        String partition = jdbc.queryForObject(
                "SELECT tableoid::regclass::text FROM events WHERE id = ? AND created_at = ?",
                String.class, e.id(), e.createdAt());
        assertThat(partition).isEqualTo("events_2027_01");

        assertThat(repository.findByKey(e.key())).contains(e);
        assertThat(repository.findByIdOnly(e.id())).contains(e);
    }

    @Test
    void partitionYoksa_insertPatlar_defaultPartitionaSessizceDusmez() {
        assertThatThrownBy(() -> repository.insert(OffsetDateTime.parse("2028-01-01T00:00:00Z"), 1, "login", null))
                .isInstanceOf(DataIntegrityViolationException.class)
                .hasMessageContaining("no partition of relation \"events\" found for row");
    }

    @Test
    void aylikSayim_toCharIleYazilmisEskiSorguylaAyniSonuc() {
        Long old = jdbc.queryForObject(
                "SELECT count(*) FROM events WHERE event_type = 'order' AND to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM') = '2026-05'",
                Long.class);
        assertThat(repository.countByTypeInMonth("order", YearMonth.of(2026, 5))).isEqualTo(old).isPositive();
    }

    @Test
    void sonOlaylar_ayBasinaYayilanAralikta_ikiPartitiondanSiraliGelir() {
        OffsetDateTime since = OffsetDateTime.of(2026, 11, 25, 0, 0, 0, 0, ZoneOffset.UTC);
        List<Event> recent = repository.recentByCustomer(7, since, 500);

        assertThat(recent).isNotEmpty()
                .allMatch(ev -> ev.customerId() == 7 && !ev.createdAt().isBefore(since));
        assertThat(recent).extracting(Event::createdAt)
                .isSortedAccordingTo((a, b) -> b.compareTo(a));
        assertThat(recent).extracting(ev -> MonthlyPartitions.monthOf(ev.createdAt()))
                .contains(YearMonth.of(2026, 11), YearMonth.of(2026, 12));
    }
}

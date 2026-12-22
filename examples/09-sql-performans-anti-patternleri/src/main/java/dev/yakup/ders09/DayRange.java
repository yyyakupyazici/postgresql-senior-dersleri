package dev.yakup.ders09;

import java.time.Instant;
import java.time.LocalDate;
import java.time.ZoneId;

/**
 * [from, to) yarı açık aralık. "BETWEEN '...00:00' AND '...23:59:59'" yazma: son saniyenin
 * mikrosaniyelerini kaçırırsın. Gün sınırını uygulamanın saat dilimiyle hesapla, DB oturumuna bırakma.
 */
public record DayRange(Instant from, Instant to) {
    public static DayRange of(LocalDate day, ZoneId zone) {
        return new DayRange(day.atStartOfDay(zone).toInstant(), day.plusDays(1).atStartOfDay(zone).toInstant());
    }
}

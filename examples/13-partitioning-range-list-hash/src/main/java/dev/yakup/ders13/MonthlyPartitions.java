package dev.yakup.ders13;

import java.time.OffsetDateTime;
import java.time.YearMonth;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;

/** Aylık partition adlandırma ve sınır hesabı. Tek doğruluk kaynağı: UTC. */
final class MonthlyPartitions {

    private static final DateTimeFormatter SUFFIX = DateTimeFormatter.ofPattern("yyyy_MM");

    private MonthlyPartitions() {}

    static String name(String parent, YearMonth month) {
        return parent + "_" + month.format(SUFFIX);
    }

    /** Dahil alt sınır: ayın ilk anı (UTC). */
    static OffsetDateTime from(YearMonth month) {
        return month.atDay(1).atStartOfDay().atOffset(ZoneOffset.UTC);
    }

    /** Hariç üst sınır: bir sonraki ayın ilk anı (UTC). Sorgularda da hep bu yarı açık aralığı kullan. */
    static OffsetDateTime to(YearMonth month) {
        return from(month.plusMonths(1));
    }

    static YearMonth monthOf(OffsetDateTime ts) {
        return YearMonth.from(ts.withOffsetSameInstant(ZoneOffset.UTC));
    }
}

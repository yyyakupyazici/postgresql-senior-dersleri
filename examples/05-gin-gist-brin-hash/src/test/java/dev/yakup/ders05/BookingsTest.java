package dev.yakup.ders05;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class BookingsTest extends PostgresTestBase {

    private static final OffsetDateTime CHECK_IN = OffsetDateTime.parse("2026-05-10T14:00:00+03:00");
    private static final OffsetDateTime CHECK_OUT = OffsetDateTime.parse("2026-05-11T11:00:00+03:00");

    @Autowired
    Bookings bookings;

    @BeforeEach
    void clean() {
        jdbc.execute("TRUNCATE booking");
    }

    @Test
    void overlapIsRejectedButAdjacentAndOtherRoomsAreFine() {
        bookings.book(42, CHECK_IN, CHECK_OUT);
        assertThatThrownBy(() -> bookings.book(42, CHECK_IN.plusHours(2), CHECK_OUT.plusHours(2)))
                .isInstanceOf(Bookings.RoomNotAvailableException.class);
        bookings.book(42, CHECK_OUT, CHECK_OUT.plusHours(3));
        bookings.book(43, CHECK_IN, CHECK_OUT);
        assertThat(jdbc.queryForObject("SELECT count(*) FROM booking", Long.class)).isEqualTo(3);
    }

    @Test
    void concurrentRequestsProduceExactlyOneBooking() throws Exception {
        List<Future<Boolean>> results = new ArrayList<>();
        try (ExecutorService pool = Executors.newFixedThreadPool(8)) {
            for (int i = 0; i < 50; i++) {
                results.add(pool.submit(() -> {
                    try {
                        bookings.book(7, CHECK_IN, CHECK_OUT);
                        return true;
                    } catch (Bookings.RoomNotAvailableException e) {
                        return false;
                    }
                }));
            }
        }
        int booked = 0;
        for (Future<Boolean> result : results) {
            booked += result.get() ? 1 : 0;
        }
        assertThat(booked).isEqualTo(1);
    }
}

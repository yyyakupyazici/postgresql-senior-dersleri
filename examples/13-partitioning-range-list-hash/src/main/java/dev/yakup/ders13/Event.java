package dev.yakup.ders13;

import java.time.OffsetDateTime;

/**
 * Bir olay. Kimliği (id, createdAt) ikilisidir: partition'lı tabloda PK partition key'i içermek zorunda.
 * createdAt her zaman UTC offset'li tutulur (timestamptz ↔ OffsetDateTime).
 */
public record Event(Long id, OffsetDateTime createdAt, long customerId, String eventType, String payload) {

    /** Uygulamanın her yerde taşıdığı "anahtar": sadece id taşırsan her lookup bütün partition'ları gezer. */
    public record Key(long id, OffsetDateTime createdAt) {}

    public Key key() {
        return new Key(id, createdAt);
    }
}

package dev.yakup.ders09;

import java.math.BigDecimal;
import java.time.Instant;

/** Liste ekranının ihtiyaç duyduğu kolonlar. Entity değil, projection: SELECT * yok. */
public record OrderRow(long id, long customerId, String status, BigDecimal total, Instant createdAt) {
}

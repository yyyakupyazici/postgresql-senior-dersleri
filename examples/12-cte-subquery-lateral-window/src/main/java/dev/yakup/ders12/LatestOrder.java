package dev.yakup.ders12;

import java.math.BigDecimal;
import java.time.OffsetDateTime;

public record LatestOrder(long customerId, long orderId, BigDecimal amount, OffsetDateTime createdAt) {
}

package dev.yakup.ders03;

import java.math.BigDecimal;
import java.time.OffsetDateTime;

/** Ekranın gerçekten gösterdiği kolonlar = covering index'in INCLUDE listesi. */
public record OrderSummary(OffsetDateTime createdAt, String status, BigDecimal amount) {
}

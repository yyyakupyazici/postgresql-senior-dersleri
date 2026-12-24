package dev.yakup.ders11;

import java.math.BigDecimal;
import java.time.LocalDate;

public record DailySales(LocalDate day, String region, long orderCount, BigDecimal revenue) {
}

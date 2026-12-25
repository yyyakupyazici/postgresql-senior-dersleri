package dev.yakup.ders12;

import java.math.BigDecimal;

public record RegionRanking(String region, long customerId, BigDecimal revenue, int rank) {
}

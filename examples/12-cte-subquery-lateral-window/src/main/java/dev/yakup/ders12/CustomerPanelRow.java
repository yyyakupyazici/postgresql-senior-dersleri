package dev.yakup.ders12;

import java.math.BigDecimal;

/** lastAmount: son 90 günde siparişi yoksa null. */
public record CustomerPanelRow(long customerId, String name, long orderCount90d, BigDecimal lastAmount) {
}

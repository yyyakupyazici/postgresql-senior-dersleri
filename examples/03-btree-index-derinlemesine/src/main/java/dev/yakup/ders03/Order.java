package dev.yakup.ders03;

import jakarta.persistence.Entity;
import jakarta.persistence.Id;
import jakarta.persistence.Table;

import java.math.BigDecimal;
import java.time.OffsetDateTime;

/**
 * Index'ler burada {@code @Table(indexes = ...)} ile TANIMLANMAZ: prod şemasını Flyway yönetir
 * (CONCURRENTLY, INCLUDE, kolon sırası gibi detaylar JPA anotasyonuyla ifade edilemez).
 */
@Entity(name = "PurchaseOrder")   // "Order" JPQL'de ORDER BY ile karışabilir
@Table(name = "orders")
public class Order {

    @Id
    private Long id;
    private Integer tenantId;
    private Integer customerId;
    private String status;
    private BigDecimal amount;
    private OffsetDateTime createdAt;
    private String note;

    protected Order() {
    }

    public Long getId() { return id; }
    public Integer getTenantId() { return tenantId; }
    public Integer getCustomerId() { return customerId; }
    public String getStatus() { return status; }
    public BigDecimal getAmount() { return amount; }
    public OffsetDateTime getCreatedAt() { return createdAt; }
    public String getNote() { return note; }
}

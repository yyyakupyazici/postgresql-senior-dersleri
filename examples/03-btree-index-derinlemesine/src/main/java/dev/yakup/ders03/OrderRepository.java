package dev.yakup.ders03;

import org.springframework.data.jpa.repository.JpaRepository;

import java.util.List;

public interface OrderRepository extends JpaRepository<Order, Long> {

    /** Entity döner: SELECT tüm kolonlar (note dahil) → covering index yetmez, heap'e gidilir. */
    List<Order> findByCustomerId(Integer customerId);

    /** DTO projection: SELECT created_at, status, amount → index-only scan mümkün. */
    List<OrderSummary> findSummariesByCustomerId(Integer customerId);
}

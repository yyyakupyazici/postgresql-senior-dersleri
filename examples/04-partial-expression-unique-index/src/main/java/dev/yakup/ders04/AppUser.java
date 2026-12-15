package dev.yakup.ders04;

import jakarta.persistence.Entity;
import jakarta.persistence.GeneratedValue;
import jakarta.persistence.GenerationType;
import jakarta.persistence.Id;
import org.hibernate.annotations.SQLRestriction;

import java.time.OffsetDateTime;

/**
 * {@code @SQLRestriction} her sorguya sabit metin olarak "deleted_at is null" ekler.
 * Bu, partial index'in predicate'iyle birebir aynıdır; planner index'i kullanabilir.
 */
@Entity
@SQLRestriction("deleted_at is null")
public class AppUser {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;
    private String email;
    private String fullName;
    private OffsetDateTime deletedAt;

    protected AppUser() {
    }

    public AppUser(String email, String fullName) {
        this.email = email;
        this.fullName = fullName;
    }

    public Long getId() { return id; }
    public String getEmail() { return email; }
    public String getFullName() { return fullName; }
    public OffsetDateTime getDeletedAt() { return deletedAt; }
}

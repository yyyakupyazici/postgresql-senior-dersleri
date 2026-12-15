package dev.yakup.ders04;

import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

import java.util.Optional;

public interface AppUserRepository extends JpaRepository<AppUser, Long> {

    /** TUZAK: Spring Data IgnoreCase için upper(email) = upper(?) üretir → lower(email) index'i kullanılamaz. */
    Optional<AppUser> findByEmailIgnoreCase(String email);

    /** Index ifadesiyle birebir aynı: lower(email). */
    @Query("select u from AppUser u where lower(u.email) = lower(:email)")
    Optional<AppUser> findActiveByEmail(@Param("email") String email);
}

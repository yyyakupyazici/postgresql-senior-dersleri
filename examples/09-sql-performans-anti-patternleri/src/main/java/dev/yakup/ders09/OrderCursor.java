package dev.yakup.ders09;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.Base64;

/**
 * Keyset imleci: bir önceki sayfanın SON satırının sıralama anahtarı.
 * İstemciye opak bir string olarak verilir; istemci içini bilmez, sadece geri yollar.
 * id, created_at eşit olduğunda sırayı benzersiz kılan tie-breaker'dır. Olmazsa satır atlanır.
 */
public record OrderCursor(Instant createdAt, long id) {

    public static OrderCursor of(OrderRow row) {
        return new OrderCursor(row.createdAt(), row.id());
    }

    public String encode() {
        // PostgreSQL timestamptz mikrosaniye hassasiyetindedir; imleç de öyle olmalı, yoksa eşitlik bozulur.
        long micros = Math.addExact(Math.multiplyExact(createdAt.getEpochSecond(), 1_000_000L), createdAt.getNano() / 1000);
        String raw = micros + ":" + id;
        return Base64.getUrlEncoder().withoutPadding().encodeToString(raw.getBytes(StandardCharsets.UTF_8));
    }

    public static OrderCursor decode(String token) {
        try {
            String raw = new String(Base64.getUrlDecoder().decode(token), StandardCharsets.UTF_8);
            int sep = raw.indexOf(':');
            long micros = Long.parseLong(raw.substring(0, sep));
            long id = Long.parseLong(raw.substring(sep + 1));
            Instant at = Instant.ofEpochSecond(Math.floorDiv(micros, 1_000_000L), Math.floorMod(micros, 1_000_000L) * 1000);
            return new OrderCursor(at, id);
        } catch (RuntimeException e) {
            throw new IllegalArgumentException("Geçersiz sayfa imleci", e);
        }
    }
}

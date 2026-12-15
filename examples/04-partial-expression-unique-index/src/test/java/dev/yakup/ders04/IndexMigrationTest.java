package dev.yakup.ders04;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class IndexMigrationTest extends PostgresTestBase {

    @Test
    void concurrentIndexesAreValid() {
        // Duplicate veri varken CREATE UNIQUE INDEX CONCURRENTLY geride INVALID index bırakır.
        assertThat(jdbc.queryForList("""
                SELECT indexrelid::regclass::text FROM pg_index
                WHERE indexrelid IN ('app_user_email_active_uq'::regclass, 'subscription_one_active'::regclass,
                                     'orders_pending_created'::regclass)
                  AND indisvalid""", String.class)).hasSize(3);
    }
}

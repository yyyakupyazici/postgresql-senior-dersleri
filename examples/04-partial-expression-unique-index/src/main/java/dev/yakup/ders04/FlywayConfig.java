package dev.yakup.ders04;

import org.springframework.boot.autoconfigure.flyway.FlywayConfigurationCustomizer;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import java.util.Map;

@Configuration
class FlywayConfig {

    /**
     * Flyway PostgreSQL'de varsayılan olarak TRANSACTION seviyesinde advisory lock alır; bu kilit
     * ayrı bir bağlantıda açık bir transaction demektir. CREATE INDEX CONCURRENTLY ise başlamadan önce
     * açık tüm transaction'ların bitmesini bekler → migration sonsuza kadar asılı kalabilir.
     * Session seviyesinde kilide geçmek bu beklemeyi ortadan kaldırır.
     */
    @Bean
    FlywayConfigurationCustomizer sessionLevelLockForConcurrentIndexes() {
        return configuration -> configuration.configuration(
                Map.of("flyway.postgresql.transactional.lock", "false"));
    }
}

package dev.yakup.ders14;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import javax.sql.DataSource;
import java.time.Clock;

@Configuration
class PartitionConfig {

    @Bean
    Clock clock() {
        return Clock.systemUTC();
    }

    /**
     * PartitionOps bilerek Spring'siz (düz JDBC): DDL'lerin hangi bağlantıda, autocommit mi, hangi
     * session ayarıyla çalıştığını tam kontrol etmek için. JdbcTemplate + @Transactional karışırsa
     * DETACH CONCURRENTLY "cannot run inside a transaction block" ile patlar.
     */
    @Bean
    PartitionOps partitionOps(DataSource dataSource, PartitionProperties props) {
        return new PartitionOps(dataSource, "public", props.lockTimeout());
    }
}

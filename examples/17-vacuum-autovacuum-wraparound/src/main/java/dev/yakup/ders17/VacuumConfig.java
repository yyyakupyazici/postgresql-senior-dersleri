package dev.yakup.ders17;

import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;

import javax.sql.DataSource;

@Configuration(proxyBeanMethods = false)
class VacuumConfig {

    @Bean
    VacuumHealthDao vacuumHealthDao(DataSource dataSource) {
        return new VacuumHealthDao(dataSource);
    }

    @Bean
    ChunkedPurger chunkedPurger(DataSource dataSource, Ders17Properties props) {
        return new ChunkedPurger(dataSource, props.purge().batchSize(), props.purge().pause());
    }

    @Bean
    SessionDao sessionDao(DataSource dataSource) {
        return new SessionDao(dataSource);
    }
}

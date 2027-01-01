package dev.yakup.ders17;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.time.Duration;

@ConfigurationProperties("ders17")
public record Ders17Properties(Purge purge, VacuumHealth vacuumHealth) {

    public record Purge(int batchSize, Duration pause, Duration retention) {}

    public record VacuumHealth(long xidAgeWarn, long horizonAgeWarn, Duration horizonDurationWarn) {}
}

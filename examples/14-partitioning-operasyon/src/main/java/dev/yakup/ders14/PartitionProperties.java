package dev.yakup.ders14;

import org.springframework.boot.context.properties.ConfigurationProperties;

import java.time.Duration;

@ConfigurationProperties("ders14.partitions")
public record PartitionProperties(String parent, int monthsAhead, int retentionMonths,
                                  Duration lockTimeout, Duration detachTimeout) {
}

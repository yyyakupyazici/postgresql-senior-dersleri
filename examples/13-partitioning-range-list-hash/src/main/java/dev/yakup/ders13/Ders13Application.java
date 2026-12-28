package dev.yakup.ders13;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.scheduling.annotation.EnableScheduling;

@SpringBootApplication
@EnableScheduling
public class Ders13Application {
    public static void main(String[] args) {
        SpringApplication.run(Ders13Application.class, args);
    }
}

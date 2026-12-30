package dev.yakup.ders15;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.dao.ConcurrencyFailureException;
import org.springframework.stereotype.Component;

import java.sql.SQLException;
import java.util.concurrent.ThreadLocalRandom;

/**
 * Dış katman: transaction YOK, sadece retry. Ayrı bean olması şart: aynı sınıf içinden
 * this.goOffDutyOnce() çağırırsan proxy devreye girmez, @Transactional sessizce yok sayılır.
 *
 * Spring 40001'i (CannotSerializeTransaction / CannotAcquireLock / PessimisticLockingFailure gibi)
 * {@link ConcurrencyFailureException} alt sınıflarına çevirir; commit anında gelen hata ise
 * TransactionSystemException içinde olabilir. Bu yüzden ayrıca SQLState'e de bakıyoruz.
 */
@Component
public class OnCallFacade {

    private final OnCallService service;
    private final int maxAttempts;

    public OnCallFacade(OnCallService service, @Value("${ders15.retry.max-attempts:5}") int maxAttempts) {
        this.service = service;
        this.maxAttempts = maxAttempts;
    }

    public OnCallRepository.Result goOffDuty(int shiftId, String doctor) throws SQLException {
        for (int attempt = 1; ; attempt++) {
            try {
                return service.goOffDutyOnce(shiftId, doctor);
            } catch (RuntimeException | SQLException e) {
                boolean retryable = e instanceof ConcurrencyFailureException || TxRetry.isRetryable(e);
                if (!retryable || attempt >= maxAttempts) {
                    throw e;
                }
                sleepJitter(attempt);
            }
        }
    }

    private static void sleepJitter(int attempt) {
        try {
            Thread.sleep(ThreadLocalRandom.current().nextLong(1, 10L * attempt + 1));
        } catch (InterruptedException ie) {
            Thread.currentThread().interrupt();
        }
    }
}

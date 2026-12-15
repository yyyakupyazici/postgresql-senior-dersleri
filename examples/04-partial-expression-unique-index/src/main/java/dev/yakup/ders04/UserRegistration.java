package dev.yakup.ders04;

import org.hibernate.exception.ConstraintViolationException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.stereotype.Service;

/**
 * "Önce existsByEmail, sonra save" yarış durumuna açıktır. Doğruluğu unique index sağlar;
 * burada sadece hatayı iş diline çeviriyoruz. Metot bilerek @Transactional DEĞİL: save kendi
 * transaction'ında hata alıp rollback olur. (Çağıran zaten bir transaction açtıysa o da rollback olur.)
 */
@Service
public class UserRegistration {

    public static class EmailAlreadyUsedException extends RuntimeException {
        public EmailAlreadyUsedException(String email, Throwable cause) {
            super("E-posta zaten kullanımda: " + email, cause);
        }
    }

    private final AppUserRepository users;

    public UserRegistration(AppUserRepository users) {
        this.users = users;
    }

    public AppUser register(String email, String fullName) {
        try {
            return users.saveAndFlush(new AppUser(email, fullName));
        } catch (DataIntegrityViolationException e) {
            // Her bütünlük hatası "e-posta dolu" değildir: index adına bak.
            if (e.getCause() instanceof ConstraintViolationException cve
                    && "app_user_email_active_uq".equals(cve.getConstraintName())) {
                throw new EmailAlreadyUsedException(email, e);
            }
            throw e;
        }
    }
}

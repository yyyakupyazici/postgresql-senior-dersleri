package dev.yakup.ders15;

import org.springframework.jdbc.datasource.DataSourceUtils;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Isolation;
import org.springframework.transaction.annotation.Transactional;

import javax.sql.DataSource;
import java.sql.SQLException;

/**
 * İç katman: tek bir deneme. İzolasyon @Transactional ile yükseltilir; Spring bağlantıyı alırken
 * Connection.setTransactionIsolation(SERIALIZABLE) çağırır, iş bitince eski seviyeye döndürür.
 * DİKKAT: retry BURADA yapılamaz (aynı transaction içinde 40001 sonrası her komut 25P02 alır),
 * o yüzden retry dıştaki {@link OnCallFacade}'da.
 */
@Service
public class OnCallService {

    private final DataSource dataSource;
    private final OnCallRepository repository = new OnCallRepository();

    public OnCallService(DataSource dataSource) {
        this.dataSource = dataSource;
    }

    @Transactional(isolation = Isolation.SERIALIZABLE)
    public OnCallRepository.Result goOffDutyOnce(int shiftId, String doctor) throws SQLException {
        // Spring'in transaction'a bağladığı bağlantıyı al (JdbcTemplate de bunu yapar)
        return repository.goOffDuty(DataSourceUtils.getConnection(dataSource), shiftId, doctor);
    }
}

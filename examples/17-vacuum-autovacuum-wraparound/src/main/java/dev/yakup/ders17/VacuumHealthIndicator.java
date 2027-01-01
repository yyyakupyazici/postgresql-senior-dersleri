package dev.yakup.ders17;

import org.springframework.boot.actuate.health.Health;
import org.springframework.boot.actuate.health.HealthIndicator;
import org.springframework.stereotype.Component;

import java.util.List;

/**
 * /actuator/health altında "vacuum" bileşeni. Bilerek hep UP döner, sorunu "warning" detayıyla bildirir:
 * Uzun bir transaction yüzünden pod'ların health'i DOWN olup load balancer'dan düşmesi ya da
 * restart edilmesi sorunu çözmez, büyütür. Bu sinyal alarm/dashboard içindir, liveness/readiness için değil.
 */
@Component("vacuum")
class VacuumHealthIndicator implements HealthIndicator {

    private final VacuumHealthDao dao;
    private final Ders17Properties.VacuumHealth limits;

    VacuumHealthIndicator(VacuumHealthDao dao, Ders17Properties props) {
        this.dao = dao;
        this.limits = props.vacuumHealth();
    }

    @Override
    public Health health() {
        List<VacuumHealthDao.HorizonHolder> holders = dao.horizonHolders();
        List<VacuumHealthDao.DatabaseXidAge> ages = dao.databaseXidAges();
        long maxXidAge = ages.isEmpty() ? 0 : ages.getFirst().xidAge();

        List<VacuumHealthDao.HorizonHolder> bad = holders.stream()
                .filter(h -> h.xidAge() > limits.horizonAgeWarn()
                        || (h.duration() != null && h.duration().compareTo(limits.horizonDurationWarn()) > 0))
                .toList();

        boolean warning = !bad.isEmpty() || maxXidAge >= limits.xidAgeWarn();
        return Health.up()
                .withDetail("warning", warning)
                .withDetail("maxDatabaseXidAge", maxXidAge)
                .withDetail("horizonHolders", bad)
                .build();
    }
}

package dev.yakup.ders04;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class UserEmailTest extends PostgresTestBase {

    @Autowired
    AppUserRepository users;

    @Autowired
    UserRegistration registration;

    @Test
    void lowerQueryMatchesTheExpressionIndex() {
        SqlCapture.clear();
        assertThat(users.findActiveByEmail("USER4711@example.COM")).isPresent();

        PlanInspector.Plan plan = plans.analyze(SqlCapture.last(), "USER4711@example.COM");
        assertThat(plan.has("Seq Scan")).as(plan.types().toString()).isFalse();
        assertThat(plan.totalBuffers()).isLessThan(10);
    }

    @Test
    void derivedIgnoreCaseQueryCannotUseIt() {
        SqlCapture.clear();
        assertThat(users.findByEmailIgnoreCase("USER4711@example.COM")).isPresent();

        String sql = SqlCapture.last();
        assertThat(sql).containsIgnoringCase("upper(");
        // Planner partial index'i tümden tarayabilir; asıl kanıt: okunan buffer sayısı index aramasının çok üstünde
        PlanInspector.Plan plan = plans.analyze(sql, "USER4711@example.COM");
        assertThat(plan.totalBuffers()).as(plan.types().toString()).isGreaterThan(500);
    }

    @Test
    void duplicateActiveEmailIsTranslatedButDeletedOnesCanBeReused() {
        assertThatThrownBy(() -> registration.register("USER1@EXAMPLE.COM", "Kopya"))
                .isInstanceOf(UserRegistration.EmailAlreadyUsedException.class);

        // user10 soft delete edilmiş: aynı e-posta yeniden alınabilir
        AppUser reborn = registration.register("user10@example.com", "Yeniden gelen");
        assertThat(reborn.getId()).isNotNull();
        jdbc.update("DELETE FROM app_user WHERE id = ?", reborn.getId());
    }
}

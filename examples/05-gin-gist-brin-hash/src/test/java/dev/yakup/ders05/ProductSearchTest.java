package dev.yakup.ders05;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.util.List;
import java.util.Map;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class ProductSearchTest extends PostgresTestBase {

    @Autowired
    ProductSearch search;

    @Test
    void containmentUsesGin() {
        List<Long> expected = jdbc.queryForList(
                "SELECT id FROM product WHERE attrs->>'brand' = 'marka42' ORDER BY id LIMIT 20", Long.class);
        assertThat(search.byAttributes(Map.of("brand", "marka42"), 20)).hasSize(20).isEqualTo(expected);

        PlanInspector.Plan plan = plans.analyze(ProductSearch.BY_ATTRS_SQL, "{\"brand\":\"marka42\"}", 20);
        assertThat(plan.uses("Bitmap Index Scan", "product_attrs_gin")).as(plan.types().toString()).isTrue();
    }

    @Test
    void textExtractionCannotUseGin() {
        PlanInspector.Plan plan = plans.analyze("SELECT id FROM product WHERE attrs->>'brand' = ?", "marka42");
        assertThat(plan.has("Seq Scan")).as(plan.types().toString()).isTrue();
    }

    /** pgjdbc'de JSONB'nin ? operatörü ?? diye yazılır; tek ? parametre sayılır. */
    @Test
    void questionMarkOperatorMustBeEscaped() {
        assertThat(jdbc.queryForObject("SELECT count(*) FROM product WHERE attrs ?? ? AND id <= ?",
                Long.class, "brand", 100)).isEqualTo(100);
    }

    @Test
    void substringSearchUsesTrigramAndEscapesWildcards() {
        assertThat(search.byNamePart("run-4711", 5)).contains(4711L);
        assertThat(search.byNamePart("%%%", 5)).isEmpty();

        PlanInspector.Plan plan = plans.analyze(ProductSearch.BY_NAME_SQL, "%run-4711%", 5);
        assertThat(plan.uses("Bitmap Index Scan", "product_name_trgm")).as(plan.types().toString()).isTrue();
    }

    @Test
    void uselessSearchesAreRejected() {
        assertThatThrownBy(() -> search.byNamePart("ab", 5)).isInstanceOf(IllegalArgumentException.class);
        assertThatThrownBy(() -> search.byAttributes(Map.of(), 5)).isInstanceOf(IllegalArgumentException.class);
    }
}

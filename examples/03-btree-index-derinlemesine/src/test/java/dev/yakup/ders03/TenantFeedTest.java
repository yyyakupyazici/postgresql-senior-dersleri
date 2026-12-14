package dev.yakup.ders03;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

import java.util.ArrayList;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

class TenantFeedTest extends PostgresTestBase {

    @Autowired
    TenantFeed feed;

    @Test
    void firstPageWalksTheCompositeIndexWithoutSorting() {
        PlanInspector.Plan plan = plans.analyze(TenantFeed.FIRST_PAGE_SQL, 42, 20);

        assertThat(plan.uses("Index Scan", "orders_tenant_created")).as(plan.types().toString()).isTrue();
        assertThat(plan.has("Sort")).isFalse();
        assertThat(plan.has("Incremental Sort")).isFalse();
        // 20 satır: birkaç index sayfası + en fazla 20 heap sayfası. Süreye değil buffer'a bakıyoruz.
        assertThat(plan.totalBuffers()).isLessThan(40);
    }

    @Test
    void nextPageUsesRowComparisonAsIndexCondition() {
        List<TenantFeed.FeedRow> first = feed.firstPage(42, 20);
        TenantFeed.FeedRow last = first.get(first.size() - 1);

        PlanInspector.Plan plan = plans.analyze(TenantFeed.NEXT_PAGE_SQL, 42, last.createdAt(), last.id(), 20);

        assertThat(plan.uses("Index Scan", "orders_tenant_created")).as(plan.types().toString()).isTrue();
        assertThat(plan.has("Sort")).isFalse();
        assertThat(plan.totalBuffers()).isLessThan(40);
    }

    @Test
    void keysetPagesNeitherSkipNorRepeatRowsWithEqualTimestamps() {
        List<Long> expected = jdbc.queryForList(
                "SELECT id FROM orders WHERE tenant_id = 7 ORDER BY created_at DESC, id DESC", Long.class);

        List<Long> paged = new ArrayList<>();
        List<TenantFeed.FeedRow> page = feed.firstPage(7, 50);
        while (!page.isEmpty()) {
            page.forEach(r -> paged.add(r.id()));
            page = feed.nextPage(7, page.get(page.size() - 1), 50);
        }
        assertThat(paged).containsExactlyElementsOf(expected);
    }
}

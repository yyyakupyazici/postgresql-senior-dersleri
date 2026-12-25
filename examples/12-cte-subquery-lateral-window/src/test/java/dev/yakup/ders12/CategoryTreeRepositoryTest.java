package dev.yakup.ders12;

import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.List;
import java.util.Map;
import java.util.stream.Collectors;

import static org.assertj.core.api.Assertions.assertThat;

class CategoryTreeRepositoryTest extends PostgresTestBase {

    @Autowired CategoryTreeRepository repository;
    @Autowired PlatformTransactionManager txManager;

    @Test
    void altAgacSeviyeSeviyeGelir_maxDepthKeser() {
        // 3'ün altı: 1 + 4 + 16 + 64 (5 seviyeli ağaçta 3 ikinci seviyede)
        List<CategoryNode> all = repository.subtree(3, 10);
        Map<Integer, Long> perDepth = all.stream().collect(Collectors.groupingBy(CategoryNode::depth, Collectors.counting()));
        assertThat(perDepth).containsExactlyInAnyOrderEntriesOf(Map.of(1, 1L, 2, 4L, 3, 16L, 4, 64L));
        assertThat(all).noneMatch(CategoryNode::cycle);

        assertThat(repository.subtree(3, 2)).hasSize(5);
    }

    @Test
    void donguluVeride_sonsuzaKadarDonmez_donguyuIsaretler() {
        // 10'un ebeveyni 3. 3'ün ebeveynini 10 yap: 3 -> 10 -> 3
        jdbc.update("UPDATE categories SET parent_id = 10 WHERE id = 3");
        // SET LOCAL: sadece bu transaction'da geçerli, pool'daki bağlantıya sızmaz
        List<CategoryNode> nodes = new TransactionTemplate(txManager).execute(tx -> {
            jdbc.execute("SET LOCAL statement_timeout = '5s'");
            return repository.subtree(3, 50);
        });
        assertThat(nodes).anyMatch(n -> n.cycle() && n.id() == 3);
        assertThat(nodes).hasSize(86);   // 85 düğüm + döngüyü kapatan 1 satır
    }
}

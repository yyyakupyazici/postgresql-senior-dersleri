package dev.yakup.ders12;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.List;

/**
 * Recursive CTE ile alt ağaç. Prod'da iki emniyet kemeri birlikte:
 * <ol>
 *   <li>{@code CYCLE id SET is_cycle USING path} (PG14+): bozuk veride (A→B→A) sonsuz döngüye girmez.</li>
 *   <li>{@code t.depth < maxDepth}: döngü olmasa da beklenmedik derinlikte patlamasın.</li>
 * </ol>
 * Üçüncüsü uygulamanın dışında: rol/endpoint seviyesinde {@code statement_timeout}.
 */
@Repository
public class CategoryTreeRepository {

    static final String SUBTREE_SQL = """
            WITH RECURSIVE tree AS (
                SELECT id, parent_id, 1 AS depth
                FROM categories
                WHERE id = ?
              UNION ALL
                SELECT c.id, c.parent_id, t.depth + 1
                FROM categories c
                JOIN tree t ON c.parent_id = t.id
                WHERE t.depth < ?
            ) CYCLE id SET is_cycle USING path
            SELECT id, parent_id, depth, is_cycle
            FROM tree
            ORDER BY depth, id
            """;

    private final JdbcTemplate jdbc;

    public CategoryTreeRepository(JdbcTemplate jdbc) {
        this.jdbc = jdbc;
    }

    public List<CategoryNode> subtree(int rootId, int maxDepth) {
        return jdbc.query(SUBTREE_SQL,
                (rs, i) -> new CategoryNode(
                        rs.getInt("id"),
                        (Integer) rs.getObject("parent_id"),
                        rs.getInt("depth"),
                        rs.getBoolean("is_cycle")),
                rootId, maxDepth);
    }
}

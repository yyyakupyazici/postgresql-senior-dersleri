package dev.yakup.ders05;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.stereotype.Repository;

import java.util.List;
import java.util.Map;

@Repository
public class ProductSearch {

    /**
     * attrs->>'brand' = ? değil, attrs @> ? : GIN index'i yalnızca desteklediği operatörle kullanılır.
     * MATERIALIZED: ORDER BY id LIMIT'in planner'ı primary key taramasına çekmesini engeller (generic plan tuzağı).
     */
    public static final String BY_ATTRS_SQL = """
            WITH hit AS MATERIALIZED (
                SELECT id FROM product WHERE attrs @> CAST(? AS jsonb)
            )
            SELECT id FROM hit ORDER BY id LIMIT ?""";

    public static final String BY_NAME_SQL = """
            WITH hit AS MATERIALIZED (
                SELECT id FROM product WHERE name ILIKE ?
            )
            SELECT id FROM hit ORDER BY id LIMIT ?""";

    private final JdbcTemplate jdbc;
    private final ObjectMapper mapper;

    public ProductSearch(JdbcTemplate jdbc, ObjectMapper mapper) {
        this.jdbc = jdbc;
        this.mapper = mapper;
    }

    public List<Long> byAttributes(Map<String, ?> attributes, int limit) {
        if (attributes.isEmpty()) {
            // attrs @> '{}' her satırla eşleşir: filtresiz arama tüm tabloyu okur
            throw new IllegalArgumentException("En az bir özellik gerekli");
        }
        return jdbc.queryForList(BY_ATTRS_SQL, Long.class, toJson(attributes), limit);
    }

    /** 3 karakterden kısa aramada trigram index'i işe yaramaz; baştan reddet. */
    public List<Long> byNamePart(String part, int limit) {
        if (part == null || part.strip().length() < 3) {
            throw new IllegalArgumentException("Arama en az 3 karakter olmalı");
        }
        return jdbc.queryForList(BY_NAME_SQL, Long.class, containsPattern(part.strip()), limit);
    }

    /** Kullanıcının yazdığı % ve _ joker sayılmasın. PostgreSQL'de varsayılan kaçış karakteri ters bölüdür. */
    static String containsPattern(String part) {
        return "%" + part.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%";
    }

    private String toJson(Map<String, ?> attributes) {
        try {
            return mapper.writeValueAsString(attributes);
        } catch (JsonProcessingException e) {
            throw new IllegalArgumentException("JSON'a çevrilemedi", e);
        }
    }
}

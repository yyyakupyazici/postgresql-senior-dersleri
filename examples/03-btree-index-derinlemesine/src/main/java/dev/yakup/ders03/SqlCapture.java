package dev.yakup.ders03;

import org.hibernate.resource.jdbc.spi.StatementInspector;

import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * Hibernate'ın ürettiği SQL'i yakalar. Testlerde bu SQL'in PLANI kontrol edilir:
 * "repository metodu hangi index'i kullanıyor?" sorusunu CI'da cevaplamanın yolu.
 */
public class SqlCapture implements StatementInspector {

    private static final List<String> CAPTURED = new CopyOnWriteArrayList<>();

    @Override
    public String inspect(String sql) {
        CAPTURED.add(sql);
        return sql;
    }

    public static void clear() {
        CAPTURED.clear();
    }

    public static String last() {
        if (CAPTURED.isEmpty()) {
            throw new IllegalStateException("Hibernate henüz SQL üretmedi");
        }
        return CAPTURED.get(CAPTURED.size() - 1);
    }
}

package dev.yakup.ders09;

import javax.sql.DataSource;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Proxy;
import java.sql.Connection;
import java.util.Set;
import java.util.concurrent.atomic.AtomicInteger;

/**
 * Testte N+1 bekçisi: DataSource'u sarar, açılan statement'ları sayar.
 * Prod'da bunun yerine datasource-proxy / p6spy ya da Hibernate statistics kullanılır.
 */
public final class StatementCounter {

    private static final Set<String> STATEMENT_METHODS = Set.of("prepareStatement", "createStatement", "prepareCall");

    private final AtomicInteger count = new AtomicInteger();
    private final DataSource dataSource;

    public StatementCounter(DataSource target) {
        this.dataSource = (DataSource) Proxy.newProxyInstance(
                DataSource.class.getClassLoader(), new Class<?>[]{DataSource.class},
                forward(target, (method, result) -> method.equals("getConnection") ? wrap((Connection) result) : result));
    }

    public DataSource dataSource() {
        return dataSource;
    }

    public int count() {
        return count.get();
    }

    public void reset() {
        count.set(0);
    }

    private Connection wrap(Connection connection) {
        return (Connection) Proxy.newProxyInstance(
                Connection.class.getClassLoader(), new Class<?>[]{Connection.class},
                forward(connection, (method, result) -> {
                    if (STATEMENT_METHODS.contains(method)) {
                        count.incrementAndGet();
                    }
                    return result;
                }));
    }

    private interface AfterCall {
        Object apply(String method, Object result);
    }

    private static InvocationHandler forward(Object target, AfterCall after) {
        return (proxy, method, args) -> {
            try {
                return after.apply(method.getName(), method.invoke(target, args));
            } catch (InvocationTargetException e) {
                throw e.getCause();
            }
        };
    }
}

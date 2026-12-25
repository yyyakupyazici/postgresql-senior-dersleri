CREATE TABLE customers (
    id      bigint PRIMARY KEY,
    name    text NOT NULL,
    region  text NOT NULL,
    segment text NOT NULL
);

CREATE TABLE categories (
    id        int PRIMARY KEY,
    parent_id int REFERENCES categories(id),
    name      text NOT NULL
);
CREATE INDEX categories_parent_id_idx ON categories (parent_id);

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    category_id int    NOT NULL REFERENCES categories(id),
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL
);
-- Top-N per customer (LATERAL ... ORDER BY created_at DESC LIMIT n) ve NOT EXISTS için.
-- id DESC: aynı created_at'te deterministik sıra (tie-breaker) index'ten gelsin.
CREATE INDEX orders_customer_created_idx ON orders (customer_id, created_at DESC, id DESC);
CREATE INDEX orders_created_at_idx ON orders (created_at);

-- Bilerek NULL'lanabilir: NOT IN tuzağı testi için. Gerçek hayatta NOT NULL + FK koy.
CREATE TABLE blocked_customers (
    customer_id bigint,
    reason      text NOT NULL
);

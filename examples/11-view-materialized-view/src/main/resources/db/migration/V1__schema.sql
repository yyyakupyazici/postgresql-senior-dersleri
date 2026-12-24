CREATE TABLE customers (
    id      bigint PRIMARY KEY,
    name    text NOT NULL,
    region  text NOT NULL
);

CREATE TABLE orders (
    id          bigint PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    status      text NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz NOT NULL
);
CREATE INDEX orders_customer_id_idx ON orders (customer_id);
CREATE INDEX orders_created_at_idx ON orders (created_at);

-- LEFT JOIN + customers.id PK: sadece orders kolonları istenirse planner join'i kaldırır
CREATE VIEW v_order_details AS
SELECT o.id, o.customer_id, o.status, o.amount, o.created_at, c.name AS customer_name, c.region
FROM orders o LEFT JOIN customers c ON c.id = o.customer_id;

CREATE MATERIALIZED VIEW mv_daily_sales AS
SELECT (o.created_at AT TIME ZONE 'Europe/Istanbul')::date AS day,
       c.region,
       count(*)      AS order_count,
       sum(o.amount) AS revenue
FROM orders o JOIN customers c ON c.id = o.customer_id
WHERE o.status = 'PAID'
GROUP BY 1, 2;
-- REFRESH ... CONCURRENTLY için zorunlu: WHERE'siz, düz kolonlardan unique index
CREATE UNIQUE INDEX mv_daily_sales_uq ON mv_daily_sales (day, region);

-- PostgreSQL matview'ın ne zaman tazelendiğini tutmaz
CREATE TABLE matview_refresh_log (
    matview      text        NOT NULL,
    is_concurrent boolean    NOT NULL,   -- "concurrently" ayrılmış kelime, kolon adı olamaz
    started_at   timestamptz NOT NULL,
    finished_at  timestamptz NOT NULL
);
CREATE INDEX matview_refresh_log_idx ON matview_refresh_log (matview, finished_at DESC);

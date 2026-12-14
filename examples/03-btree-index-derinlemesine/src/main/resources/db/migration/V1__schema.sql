CREATE TABLE orders (
    id          bigint        PRIMARY KEY,
    tenant_id   int           NOT NULL,
    customer_id int           NOT NULL,
    status      text          NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL,
    note        text
);

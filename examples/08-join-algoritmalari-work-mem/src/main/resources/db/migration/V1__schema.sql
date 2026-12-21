CREATE TABLE customers (
    id   bigint PRIMARY KEY,
    name text NOT NULL
);
CREATE TABLE orders (
    id          bigint        PRIMARY KEY,
    customer_id bigint        NOT NULL REFERENCES customers,
    total       numeric(12,2) NOT NULL
);
CREATE TABLE payments (
    id       bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    order_id bigint        NOT NULL REFERENCES orders,
    amount   numeric(12,2) NOT NULL
);
-- FOREIGN KEY index oluşturmaz; nested loop'un iç tarafı için elle ekliyoruz.
CREATE INDEX orders_customer_idx ON orders (customer_id);
CREATE INDEX payments_order_idx  ON payments (order_id);

-- Ders 16 örnek şeması: transfer (deadlock), FK (FOR KEY SHARE), iş kuyruğu (SKIP LOCKED)
CREATE TABLE accounts (
    id      bigint PRIMARY KEY,
    balance numeric(14,2) NOT NULL CHECK (balance >= 0)
);

CREATE TABLE customers (
    id    bigint PRIMARY KEY,
    email text   NOT NULL UNIQUE,
    name  text   NOT NULL
);

CREATE TABLE orders (
    id          bigserial PRIMARY KEY,
    customer_id bigint NOT NULL REFERENCES customers(id),
    amount      numeric(12,2) NOT NULL
);
CREATE INDEX orders_customer_idx ON orders(customer_id);

CREATE TABLE jobs (
    id          bigserial   PRIMARY KEY,
    queue       text        NOT NULL,
    status      text        NOT NULL DEFAULT 'pending',  -- pending | running | done | dead
    payload     text        NOT NULL,
    attempts    int         NOT NULL DEFAULT 0,
    run_after   timestamptz NOT NULL DEFAULT now(),
    locked_by   text,
    lease_until timestamptz,
    done_at     timestamptz
);
-- Claim sorgusu sadece bekleyen işlere bakar: küçük, sıcak bir partial index.
CREATE INDEX jobs_claim_idx  ON jobs (queue, run_after, id) WHERE status = 'pending';
CREATE INDEX jobs_reaper_idx ON jobs (lease_until)          WHERE status = 'running';

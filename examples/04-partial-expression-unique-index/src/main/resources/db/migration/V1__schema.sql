CREATE TABLE app_user (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    email      text NOT NULL,
    full_name  text NOT NULL,
    deleted_at timestamptz
);

CREATE TABLE orders (
    id          bigint        PRIMARY KEY,
    customer_id int           NOT NULL,
    status      text          NOT NULL,
    amount      numeric(12,2) NOT NULL,
    created_at  timestamptz   NOT NULL
);

CREATE TABLE subscription (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id int    NOT NULL,
    plan        text   NOT NULL,
    status      text   NOT NULL
);

CREATE TABLE accounts (
    id       bigint PRIMARY KEY,
    owner    text   NOT NULL,
    balance  numeric(12,2) NOT NULL CHECK (balance >= 0),
    version  int    NOT NULL DEFAULT 0
);

CREATE TABLE counters (
    name  text PRIMARY KEY,
    value bigint NOT NULL
);

-- İş kuralı: her vardiyada en az bir nöbetçi. Constraint ile ifade edilemez -> SERIALIZABLE.
CREATE TABLE on_call (
    shift_id int     NOT NULL,
    doctor   text    NOT NULL,
    on_duty  boolean NOT NULL DEFAULT true,
    PRIMARY KEY (shift_id, doctor)      -- shift_id ile başlıyor: SIRead lock'lar dar kalır
);

# Laboratuvar imajı: PostgreSQL 17 + PgBouncer. Veritabanını calistir.sh kendisi kurar ve siler.
FROM postgres:17
RUN apt-get update && apt-get install -y --no-install-recommends pgbouncer && rm -rf /var/lib/apt/lists/*
WORKDIR /architect
COPY --chown=postgres:postgres . .
USER postgres
ENTRYPOINT ["./calistir.sh"]

-- Ölçüm araçları: her laboratuvar aynı iki fonksiyonu kullanır.
CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
CREATE EXTENSION IF NOT EXISTS pgstattuple;
CREATE EXTENSION IF NOT EXISTS pgcrypto;
CREATE EXTENSION IF NOT EXISTS btree_gist;
CREATE SCHEMA IF NOT EXISTS lab;

-- Plan ağacını "Limit > Nested Loop > Index Scan(x)" biçiminde özetler
CREATE OR REPLACE FUNCTION lab.plan_ozeti(p jsonb) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE c jsonb; s text := ''; ad text;
BEGIN
  ad := (p->>'Node Type') || coalesce('(' || coalesce(p->>'Index Name', p->>'Relation Name') || ')', '');
  FOR c IN SELECT * FROM jsonb_array_elements(coalesce(p->'Plans', '[]')) LOOP
    s := s || CASE WHEN s = '' THEN '' ELSE ' + ' END || lab.plan_ozeti(c);
  END LOOP;
  RETURN ad || CASE WHEN s = '' THEN '' ELSE ' > ' || s END;
END $$;

-- Sorguyu iki kez çalıştırır (ilki cache'i ısıtır), ikincisini raporlar. ms = Execution Time
CREATE OR REPLACE FUNCTION lab.olc(etiket text, sorgu text,
    OUT senaryo text, OUT ms numeric, OUT buffer bigint, OUT temp bigint, OUT tahmin bigint, OUT gercek bigint, OUT plan text)
LANGUAGE plpgsql AS $$
DECLARE j jsonb; p jsonb;
BEGIN
  FOR i IN 1..2 LOOP EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || sorgu INTO j; END LOOP;
  p := j->0->'Plan';
  senaryo := etiket;
  ms      := round((j->0->>'Execution Time')::numeric, 2);
  buffer  := (p->>'Shared Hit Blocks')::bigint + (p->>'Shared Read Blocks')::bigint;
  temp    := (p->>'Temp Written Blocks')::bigint;
  tahmin  := (p->>'Plan Rows')::bigint;
  gercek  := (p->>'Actual Rows')::numeric::bigint;
  plan    := left(lab.plan_ozeti(p), 110);
END $$;

-- Yazma maliyeti: süre + üretilen WAL
CREATE OR REPLACE FUNCTION lab.yaz(etiket text, komut text,
    OUT senaryo text, OUT ms numeric, OUT wal text, OUT satir bigint)
LANGUAGE plpgsql AS $$
DECLARE l pg_lsn := pg_current_wal_insert_lsn(); t timestamptz := clock_timestamp();
BEGIN
  EXECUTE komut; GET DIAGNOSTICS satir = ROW_COUNT;
  senaryo := etiket;
  ms  := round(extract(epoch FROM clock_timestamp() - t) * 1000, 1);
  wal := pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_insert_lsn(), l));
END $$;

-- PG18 öncesi için uuidv7 (PG18+'ta yerleşik uuidv7() var)
CREATE OR REPLACE FUNCTION lab.uuid7(ts timestamptz DEFAULT clock_timestamp()) RETURNS uuid LANGUAGE sql VOLATILE AS $$
  SELECT encode(set_byte(set_byte(
           overlay(uuid_send(gen_random_uuid()) PLACING substring(int8send((extract(epoch FROM ts) * 1000)::bigint) FROM 3) FROM 1 FOR 6),
           6, (b'0111' || get_byte(uuid_send(gen_random_uuid()), 6)::bit(4))::bit(8)::int),
           8, (b'10'   || get_byte(uuid_send(gen_random_uuid()), 8)::bit(6))::bit(8)::int), 'hex')::uuid
$$;

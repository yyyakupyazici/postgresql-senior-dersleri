-- Alıştırma: login ekranı (e-posta büyük/küçük harf duyarsız)
\set cid random(1, 100000)
SELECT id, name FROM ders10.customers WHERE lower(email) = lower('User' || :cid || '@Example.com');

-- city -> country bağımlı; planner bunu kendiliğinden bilemez.
CREATE STATISTICS orders_geo_st (ndistinct, dependencies, mcv) ON country, city FROM orders;
-- Çift sayısı hedefi (varsayılan 100) aşarsa MCV listesine kimin girdiği her ANALYZE'da değişir, tahmin de oynar.
ALTER STATISTICS orders_geo_st SET STATISTICS 300;
-- CREATE STATISTICS sadece tanımdır; ANALYZE çalışana kadar planı değiştirmez.
ANALYZE orders;

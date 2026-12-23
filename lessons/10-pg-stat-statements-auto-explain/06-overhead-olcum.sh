#!/usr/bin/env bash
# 06-overhead.sql tek ölçüm; bu script her ayarı 7 kez koşup medyanı verir. PGHOST/PGUSER ortamdan.
PSQL="psql -qAt -d ${PGDATABASE:-dersler}"
Q="SELECT count(*) FROM ders10.orders o JOIN ders10.customers c ON c.id = o.customer_id;"
for cfg in "none" "timing_on" "timing_off" "sample"; do
 case $cfg in
  none) S="";;
  timing_on) S="LOAD 'auto_explain'; SET auto_explain.log_min_duration='10s'; SET auto_explain.log_analyze=on; SET auto_explain.log_timing=on;";;
  timing_off) S="LOAD 'auto_explain'; SET auto_explain.log_min_duration='10s'; SET auto_explain.log_analyze=on; SET auto_explain.log_timing=off;";;
  sample) S="LOAD 'auto_explain'; SET auto_explain.log_min_duration='10s'; SET auto_explain.log_analyze=on; SET auto_explain.log_timing=on; SET auto_explain.sample_rate=0.1;";;
 esac
 printf "%s\n" "SET jit=off; $S" '\timing on' "$Q" "$Q" "$Q" "$Q" "$Q" "$Q" "$Q" | $PSQL | grep Time | awk '{print $2}' | sort -n | awk -v c=$cfg '{a[NR]=$1} END{print c, "median", a[int((NR+1)/2)], "min", a[1], "max", a[NR]}'
done

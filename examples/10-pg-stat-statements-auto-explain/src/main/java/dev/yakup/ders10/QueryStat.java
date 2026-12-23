package dev.yakup.ders10;

/**
 * pg_stat_statements'tan bir sorgu (queryid) için toplanmış sayaçlar.
 * Aynı queryid farklı kullanıcı / toplevel değerleriyle birden çok satır olabilir; repository bunları toplar.
 */
public record QueryStat(long queryId,
                        String query,
                        long calls,
                        double totalExecMs,
                        long rows,
                        long sharedBlks,
                        long tempBlksWritten) {

    public double meanExecMs() {
        return calls == 0 ? 0 : totalExecMs / calls;
    }

    /** Çağrı başına okunan (hit + read) sayfa: süreden çok daha kararlı bir ölçü. */
    public double blksPerCall() {
        return calls == 0 ? 0 : (double) sharedBlks / calls;
    }

    public double rowsPerCall() {
        return calls == 0 ? 0 : (double) rows / calls;
    }

    /** this - earlier: iki snapshot arasında olan biten. */
    public QueryStat minus(QueryStat earlier) {
        if (earlier == null) {
            return this;
        }
        return new QueryStat(queryId, query,
                calls - earlier.calls,
                totalExecMs - earlier.totalExecMs,
                rows - earlier.rows,
                sharedBlks - earlier.sharedBlks,
                tempBlksWritten - earlier.tempBlksWritten);
    }

    public String shortQuery(int max) {
        String oneLine = query.replaceAll("\\s+", " ").trim();
        return oneLine.length() <= max ? oneLine : oneLine.substring(0, max) + "…";
    }
}

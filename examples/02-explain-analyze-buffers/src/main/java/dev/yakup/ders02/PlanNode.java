package dev.yakup.ders02;

/**
 * EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) çıktısındaki tek bir plan node'u.
 * planRows ve actualRows, PostgreSQL'deki gibi DÖNGÜ BAŞINA değerlerdir.
 */
public record PlanNode(
        String nodeType,
        String relationName,
        String indexName,
        double planRows,
        double actualRows,
        long actualLoops,
        long sharedHitBlocks,
        long sharedReadBlocks,
        long tempWrittenBlocks) {

    /** Tahmin ile gerçek arasındaki kat farkı (her zaman >= 1). 0 satır, 1 sayılır. */
    public double estimateErrorFactor() {
        double est = Math.max(planRows, 1);
        double act = Math.max(actualRows, 1);
        return Math.max(est, act) / Math.min(est, act);
    }

    public boolean isSeqScanOn(String table) {
        return nodeType.contains("Seq Scan") && table.equals(relationName);
    }
}

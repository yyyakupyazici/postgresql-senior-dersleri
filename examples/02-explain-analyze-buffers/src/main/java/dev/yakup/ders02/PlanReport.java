package dev.yakup.ders02;

import java.util.Comparator;
import java.util.List;

/** Bir sorgunun gerçek çalışma planının özeti. */
public record PlanReport(List<PlanNode> nodes, double planningTimeMs, double executionTimeMs, String rawJson) {

    public PlanNode root() {
        return nodes.getFirst();
    }

    public boolean hasSeqScanOn(String table) {
        return nodes.stream().anyMatch(n -> n.isSeqScanOn(table));
    }

    /** Kök node'un buffer sayısı alt node'ları da kapsar (kümülatif). */
    public long totalSharedBlocks() {
        return root().sharedHitBlocks() + root().sharedReadBlocks();
    }

    public long totalTempWrittenBlocks() {
        return root().tempWrittenBlocks();
    }

    /** Plandaki en kötü cardinality tahmini. */
    public PlanNode worstEstimate() {
        return nodes.stream().max(Comparator.comparingDouble(PlanNode::estimateErrorFactor)).orElseThrow();
    }
}

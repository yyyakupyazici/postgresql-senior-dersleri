package dev.yakup.ders12;

/** cycle=true: bu satır bir döngüyü kapatıyor (veri bozuk). */
public record CategoryNode(int id, Integer parentId, int depth, boolean cycle) {
}

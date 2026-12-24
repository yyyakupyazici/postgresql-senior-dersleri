package dev.yakup.ders11;

public enum RefreshResult {
    /** Matview tazelendi ve matview_refresh_log'a yazıldı. */
    REFRESHED,
    /** Başka bir instance/pod aynı matview'ı tazeliyor (advisory lock alınamadı); bu tur atlandı. */
    SKIPPED_ALREADY_RUNNING
}

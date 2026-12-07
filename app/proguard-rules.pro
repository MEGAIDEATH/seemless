# Seemless release rules. Room, Media3, WorkManager and Coil ship their own consumer rules.
# Workers are instantiated reflectively by WorkManager.
-keep class com.seemless.app.scan.LoopScanWorker { <init>(...); }

# Keep RoomDatabase implementations and their no-arg constructors under R8 Full Mode.
# Prevents WorkManagerInitializer startup crash (WorkDatabase_Impl.<init>() stripped by R8).
-keep class * extends androidx.room.RoomDatabase {
    <init>();
}
-keep class androidx.work.impl.WorkDatabase_Impl {
    *;
}

# Keep WorkManager InputMerger and Worker implementations instantiated via reflection.
-keep class * extends androidx.work.InputMerger {
    public <init>();
}
-keep class * extends androidx.work.ListenableWorker {
    public <init>(...);
}

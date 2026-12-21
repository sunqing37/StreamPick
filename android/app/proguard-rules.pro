# WorkManager persists this fully qualified class name across app upgrades.
-keep class app.streampick.TransferWorker { public <init>(android.content.Context, androidx.work.WorkerParameters); }

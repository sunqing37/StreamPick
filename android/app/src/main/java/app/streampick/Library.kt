package app.streampick

import android.content.Context
import android.net.Uri
import androidx.media3.common.StreamKey
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.cache.NoOpCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.offline.DownloadRequest
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import java.io.File
import java.security.MessageDigest
import org.json.JSONObject

data class Entry(
    val source: Source,
    val keys: String = "",
    val tracks: String = "",
    val created: Long = System.currentTimeMillis(),
    val generation: String = "",
    val state: String = "排队中",
    val progress: Int = -1,
    val downloaded: Long = 0,
    val output: String = "",
    val error: String = ""
) {
    val id: String by lazy {
        MessageDigest.getInstance("SHA-256").digest((source.url + "\n" + keys).toByteArray())
            .joinToString("") { "%02x".format(it) }
    }
    val complete get() = state == "已完成"
    val stopped get() = state == "已暂停" || state == "失败"
    val location get() = if (source.stream) "应用内离线" else "Download/StreamPick"
    fun folder(context: Context) = File(context.filesDir, id)
    fun cache(context: Context) = SimpleCache(folder(context), NoOpCacheEvictor(), db(context))
    fun request() = DownloadRequest.Builder(id, Uri.parse(source.url))
        .setMimeType(source.mime)
        .setStreamKeys(keys.split(',').filter { it.isNotBlank() }.map { key ->
            val (period, group, index) = key.split('.').map(String::toInt)
            StreamKey(period, group, index)
        }).build()

    // Explicit keys keep records readable across R8 builds.
    fun encode() = JSONObject()
        .put("url", source.url).put("mime", source.mime).put("size", source.size)
        .put("title", source.displayTitle).put("contentDurationMs", source.contentDurationMs)
        .put("keys", keys).put("tracks", tracks).put("created", created)
        .put("generation", generation).put("state", state).put("progress", progress)
        .put("downloaded", downloaded).put("output", output).put("error", error).toString()

    companion object {
        private var provider: StandaloneDatabaseProvider? = null
        @Synchronized fun db(context: Context): StandaloneDatabaseProvider =
            provider ?: StandaloneDatabaseProvider(context.applicationContext).also { provider = it }

        fun decode(raw: String) = with(JSONObject(raw)) {
            Entry(Source(getString("url"), getString("mime"), getLong("size"),
                optString("title"), optLong("contentDurationMs")),
                getString("keys"), getString("tracks"), getLong("created"), getString("generation"),
                getString("state"), getInt("progress"), getLong("downloaded"), getString("output"),
                getString("error"))
        }
    }
}

class Library(private val context: Context) {
    val records = context.getSharedPreferences("library", Context.MODE_PRIVATE)
    private val work = WorkManager.getInstance(context)
    fun all() = records.all.values.mapNotNull {
        runCatching { Entry.decode(it as String) }.getOrNull()
    }.sortedByDescending { it.created }
    fun read(id: String) = records.getString(id, null)?.let { Entry.decode(it) }
    private fun write(entry: Entry) = records.edit().putString(entry.id, entry.encode()).apply()
    fun addCopy(entry: Entry) = write(entry)

    fun enqueue(entry: Entry, remove: Boolean = false): Boolean = synchronized(records) {
        val current = read(entry.id)
        if (current != null && (current.generation != entry.generation ||
                (!remove && !current.stopped))) return false
        val job = OneTimeWorkRequestBuilder<TransferWorker>()
            .setInputData(workDataOf("id" to entry.id, "remove" to remove))
            .setConstraints(Constraints.Builder().setRequiredNetworkType(
                if (remove) NetworkType.NOT_REQUIRED else NetworkType.CONNECTED
            ).build()).build()
        write(entry.copy(generation = job.id.toString(), state = if (remove) "删除中" else "排队中", error = ""))
        work.enqueueUniqueWork(entry.id, ExistingWorkPolicy.REPLACE, job)
        true
    }

    fun pause(entry: Entry): Unit = synchronized(records) {
        val current = read(entry.id) ?: return@synchronized
        if (current.complete || current.state == "删除中") return@synchronized
        write(current.copy(generation = "", state = "已暂停"))
        work.cancelUniqueWork(entry.id)
        Unit
    }

    fun forget(entry: Entry) = synchronized(records) {
        if (read(entry.id)?.generation == entry.generation) records.edit().remove(entry.id).apply()
    }

    fun update(entry: Entry) = synchronized(records) {
        if (read(entry.id)?.generation != entry.generation) throw InterruptedException()
        write(entry)
    }
}

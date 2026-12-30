package com.smartisan.music.data.playlist

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Embedded
import androidx.room.Entity
import androidx.room.ForeignKey
import androidx.room.Index
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Relation
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.room.Transaction
import kotlinx.coroutines.flow.Flow

@Entity(tableName = "user_playlists")
internal data class PlaylistEntity(
    @PrimaryKey val playlistId: String,
    val name: String,
    val createdAt: Long,
    val updatedAt: Long,
)

@Entity(
    tableName = "user_playlist_entries",
    primaryKeys = ["playlistId", "mediaId"],
    foreignKeys = [
        ForeignKey(
            entity = PlaylistEntity::class,
            parentColumns = ["playlistId"],
            childColumns = ["playlistId"],
            onDelete = ForeignKey.CASCADE,
        ),
    ],
    indices = [
        Index("playlistId"),
        Index(value = ["playlistId", "sortOrder"], unique = true),
    ],
)
internal data class PlaylistEntryEntity(
    val playlistId: String,
    val mediaId: String,
    val sortOrder: Int,
    val addedAt: Long,
)

internal data class PlaylistSummaryRow(
    val playlistId: String,
    val name: String,
    val createdAt: Long,
    val updatedAt: Long,
    val songCount: Int,
)

internal data class PlaylistDetailRecord(
    @Embedded val playlist: PlaylistEntity,
    @Relation(
        parentColumn = "playlistId",
        entityColumn = "playlistId",
        entity = PlaylistEntryEntity::class,
    )
    val entries: List<PlaylistEntryEntity>,
)

/**
 * 网易云曲目缓存。
 *
 * 只存"能被本地各页面识别"的最小元数据：mediaId 用 `netease-<songId>`，
 * 这样播放列表、我喜欢的歌曲、专辑、艺术家等原生页面都能像本地歌曲一样解析到它。
 */
@Entity(tableName = "online_tracks")
internal data class OnlineTrackEntity(
    @PrimaryKey val mediaId: String,
    val songId: Long,
    val name: String,
    val artist: String,
    val album: String,
    val coverUrl: String,
    val durationMs: Long,
    val source: String,
    val updatedAt: Long,
)

@Dao
internal interface OnlineTrackDao {
    @Query("SELECT * FROM online_tracks")
    fun observeAll(): Flow<List<OnlineTrackEntity>>

    @Query("SELECT * FROM online_tracks")
    suspend fun getAll(): List<OnlineTrackEntity>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertAll(tracks: List<OnlineTrackEntity>)

    @Query("DELETE FROM online_tracks WHERE source = :source")
    suspend fun deleteBySource(source: String)

    @Query("DELETE FROM online_tracks")
    suspend fun clearAll()
}

@Dao
internal interface PlaylistDao {

    @Query(
        """
        SELECT p.playlistId, p.name, p.createdAt, p.updatedAt, COUNT(e.mediaId) AS songCount
        FROM user_playlists AS p
        LEFT JOIN user_playlist_entries AS e ON e.playlistId = p.playlistId
        GROUP BY p.playlistId
        ORDER BY p.createdAt ASC
        """,
    )
    fun observePlaylistSummaries(): Flow<List<PlaylistSummaryRow>>

    @Transaction
    @Query("SELECT * FROM user_playlists WHERE playlistId = :playlistId LIMIT 1")
    fun observePlaylistDetail(playlistId: String): Flow<PlaylistDetailRecord?>

    @Query("SELECT name FROM user_playlists ORDER BY createdAt ASC")
    suspend fun getPlaylistNames(): List<String>

    @Query("SELECT * FROM user_playlists WHERE playlistId = :playlistId LIMIT 1")
    suspend fun getPlaylist(playlistId: String): PlaylistEntity?

    @Query("SELECT EXISTS(SELECT 1 FROM user_playlists WHERE name = :name)")
    suspend fun hasPlaylistWithName(name: String): Boolean

    @Query(
        """
        SELECT EXISTS(
            SELECT 1 FROM user_playlists
            WHERE name = :name AND playlistId != :playlistId
        )
        """,
    )
    suspend fun hasPlaylistWithNameExcept(name: String, playlistId: String): Boolean

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertPlaylist(entity: PlaylistEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertPlaylist(entity: PlaylistEntity)

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsertPlaylistEntries(entries: List<PlaylistEntryEntity>)

    @Query(
        """
        UPDATE user_playlists
        SET name = :name, updatedAt = :updatedAt
        WHERE playlistId = :playlistId
        """,
    )
    suspend fun updatePlaylistName(
        playlistId: String,
        name: String,
        updatedAt: Long,
    )

    @Query("UPDATE user_playlists SET updatedAt = :updatedAt WHERE playlistId = :playlistId")
    suspend fun touchPlaylist(
        playlistId: String,
        updatedAt: Long,
    )

    @Query("DELETE FROM user_playlists WHERE playlistId IN (:playlistIds)")
    suspend fun deletePlaylists(playlistIds: Set<String>)

    /** 早期版本把网易云歌单同步成了本地歌单，这里筛出那批残留。 */
    @Query("SELECT playlistId FROM user_playlists WHERE playlistId LIKE 'netease-%'")
    suspend fun getSyncedOnlinePlaylistIds(): List<String>

    @Query("DELETE FROM user_playlist_entries WHERE playlistId IN (:playlistIds)")
    suspend fun deleteEntriesOfPlaylists(playlistIds: Set<String>)

    @Query(
        """
        SELECT mediaId FROM user_playlist_entries
        WHERE playlistId = :playlistId
        ORDER BY sortOrder ASC
        """,
    )
    suspend fun getPlaylistMediaIds(playlistId: String): List<String>

    @Query(
        """
        SELECT * FROM user_playlist_entries
        WHERE playlistId = :playlistId
        ORDER BY sortOrder ASC
        """,
    )
    suspend fun getPlaylistEntries(playlistId: String): List<PlaylistEntryEntity>

    @Query(
        """
        SELECT DISTINCT playlistId FROM user_playlist_entries
        WHERE mediaId IN (:mediaIds)
        """,
    )
    suspend fun getPlaylistIdsContainingMediaIds(mediaIds: Set<String>): List<String>

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertPlaylistEntries(entries: List<PlaylistEntryEntity>)

    @Query("DELETE FROM user_playlist_entries WHERE playlistId = :playlistId")
    suspend fun clearPlaylistEntries(playlistId: String)
}

@Database(
    entities = [PlaylistEntity::class, PlaylistEntryEntity::class, OnlineTrackEntity::class],
    version = 2,
    exportSchema = false,
)
internal abstract class PlaylistDatabase : RoomDatabase() {
    abstract fun playlistDao(): PlaylistDao

    abstract fun onlineTrackDao(): OnlineTrackDao

    companion object {
        @Volatile
        private var instance: PlaylistDatabase? = null

        // 1 → 2：新增 online_tracks，老用户的本地歌单原样保留
        private val Migration1To2 =
            object : Migration(1, 2) {
                override fun migrate(db: SupportSQLiteDatabase) {
                    db.execSQL(
                        """
                        CREATE TABLE IF NOT EXISTS `online_tracks` (
                            `mediaId` TEXT NOT NULL,
                            `songId` INTEGER NOT NULL,
                            `name` TEXT NOT NULL,
                            `artist` TEXT NOT NULL,
                            `album` TEXT NOT NULL,
                            `coverUrl` TEXT NOT NULL,
                            `durationMs` INTEGER NOT NULL,
                            `source` TEXT NOT NULL,
                            `updatedAt` INTEGER NOT NULL,
                            PRIMARY KEY(`mediaId`)
                        )
                        """.trimIndent(),
                    )
                }
            }

        fun getInstance(context: Context): PlaylistDatabase {
            return instance ?: synchronized(this) {
                instance ?: Room.databaseBuilder(
                    context.applicationContext,
                    PlaylistDatabase::class.java,
                    "user_playlists.db",
                )
                    .addMigrations(Migration1To2)
                    .build()
                    .also { instance = it }
            }
        }
    }
}

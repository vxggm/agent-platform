package com.agentpad.workspace2

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.os.Binder
import android.os.ParcelFileDescriptor
import android.os.Process
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.system.StructStat
import android.webkit.MimeTypeMap
import java.io.File
import java.io.FileNotFoundException
import java.util.Locale

/**
 * 照搬 Operit2 preview.49 的 OperitOpenFileProvider（逐行对齐，仅改包名）。
 *
 * 【为什么必须有这个类】targetSdk=30 下把 App 私有目录的 file:// URI 交给
 * 外部应用（系统安装器 / 其它查看器）会触发 StrictMode 的
 * FileUriExposedException 直接崩溃 —— 主人装机实测 helloworld.apk 就是这么炸的。
 * 正解是 ContentProvider 生成 content:// URI，并让 Android 管理精确读取授权。
 *
 * 只提供只读、单文件、精确 inode 校验，没有 grant 数据库、没有 root 导出。
 */
class OperitOpenFileProvider : ContentProvider() {
    companion object {
        /** 为规范化的真实文件生成稳定定位符（含设备号 + inode）。 */
        fun uriForFile(context: Context, file: File): Uri {
            val canonical = file.canonicalFile
            if (!canonical.isFile || !canonical.canRead()) throw FileNotFoundException("Selected file is unavailable")
            val stat = Os.stat(canonical.path)
            if (!OsConstants.S_ISREG(stat.st_mode)) throw FileNotFoundException("Selected file is not a regular file")
            return Uri.Builder().scheme("content").authority("${context.packageName}.openfiles")
                .appendPath(identity(stat)).appendPath(canonical.path).build()
        }

        /** 标识原始 inode，同时允许文件所有者更新内容而定位符不变。 */
        private fun identity(stat: StructStat): String = "${stat.st_dev}:${stat.st_ino}"
    }

    /** 不创建任何存储/注册/运行时，纯透传。 */
    override fun onCreate(): Boolean = true

    /** 从同一个校验过的描述符读元数据。 */
    override fun query(uri: Uri, projection: Array<out String>?, selection: String?, selectionArgs: Array<out String>?, sortOrder: String?): Cursor {
        val file = source(uri)
        val size = openReadOnly(uri, file).use { Os.fstat(it.fileDescriptor).st_size }
        val columns = (projection ?: arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE))
            .filter { it == OpenableColumns.DISPLAY_NAME || it == OpenableColumns.SIZE }.toTypedArray()
        return MatrixCursor(columns, 1).apply {
            addRow(columns.map { if (it == OpenableColumns.DISPLAY_NAME) file.name else size }.toTypedArray())
        }
    }

    /** 只对已授权且可用的文件解析真实扩展名的 MIME。 */
    override fun getType(uri: Uri): String {
        val file = source(uri)
        openReadOnly(uri, file).use { }
        return MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase(Locale.ROOT))
            ?: "application/octet-stream"
    }

    /** 每个读取者独立 seek 偏移，拒绝所有可写模式。 */
    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor {
        if (mode != "r") throw FileNotFoundException("File access is read-only")
        return openReadOnly(uri, source(uri))
    }

    override fun insert(uri: Uri, values: ContentValues?): Uri = throw UnsupportedOperationException("Read-only provider")

    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Read-only provider")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Read-only provider")

    /** 要求 Android 的精确读取授权，才解析私有的文件路径定位符。 */
    private fun source(uri: Uri): File {
        val owner = checkNotNull(context)
        if (Binder.getCallingUid() != Process.myUid() && owner.checkUriPermission(
                uri, Binder.getCallingPid(), Binder.getCallingUid(), Intent.FLAG_GRANT_READ_URI_PERMISSION,
            ) != PackageManager.PERMISSION_GRANTED) throw SecurityException("File read permission is missing")
        val parts = uri.pathSegments
        if (uri.scheme != "content" || uri.authority != "${owner.packageName}.openfiles" ||
            uri.query != null || uri.fragment != null || parts.size != 2) throw FileNotFoundException("Invalid file URI")
        val file = File(parts[1])
        if (!file.isAbsolute || file.canonicalFile != file || uriForFile(owner, file) != uri) {
            throw FileNotFoundException("Selected file is unavailable or has changed")
        }
        return file
    }

    /** 打开后复查 inode，防止替换路径名把已有授权重定向到别的文件。 */
    private fun openReadOnly(uri: Uri, file: File): ParcelFileDescriptor {
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        try {
            val stat = Os.fstat(descriptor.fileDescriptor)
            if (!OsConstants.S_ISREG(stat.st_mode) || identity(stat) != uri.pathSegments[0] || file.canonicalFile != file) {
                throw FileNotFoundException("Selected file is unavailable or has changed")
            }
            Os.lseek(descriptor.fileDescriptor, 0, OsConstants.SEEK_CUR)
            return descriptor
        } catch (error: Exception) {
            descriptor.close()
            throw error
        }
    }
}

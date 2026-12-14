package com.kongvalley.pdf_editor_flutter

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.print.PageRange
import android.print.PrintAttributes
import android.print.PrintDocumentAdapter
import android.print.PrintDocumentInfo
import android.print.PrintManager
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

class MainActivity : FlutterActivity() {
  companion object {
    private const val CHANNEL_NAME = "pdf_editor_flutter/native"
    private const val REQ_CREATE_DOCUMENT = 41001
    private const val REQ_OPEN_DOCUMENT_TREE = 41002
  }

  private val mainHandler = Handler(Looper.getMainLooper())
  private val ioExecutor = Executors.newSingleThreadExecutor()
  private val seq = AtomicInteger(0)

  private var methodChannel: MethodChannel? = null

  private val pendingLock = Any()
  private val pendingExternalPaths = mutableListOf<String>()
  private var externalFilesConsumed = false

  private var pendingSaveResult: MethodChannel.Result? = null
  private var pendingSaveSuggestedName: String = "document.pdf"
  private var pendingSaveExt: String = "pdf"

  private var pendingDirResult: MethodChannel.Result? = null

  private data class SafFileTarget(
    val uri: Uri,
    val displayName: String,
  )

  private val safFileTargets = ConcurrentHashMap<String, SafFileTarget>()
  private val safDirTargets = ConcurrentHashMap<String, Uri>()

  override fun onCreate(savedInstanceState: Bundle?) {
    super.onCreate(savedInstanceState)
    handleIncomingIntent(intent, notifyIfConsumed = false)
  }

  override fun onNewIntent(intent: Intent) {
    super.onNewIntent(intent)
    setIntent(intent)
    handleIncomingIntent(intent, notifyIfConsumed = true)
  }

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)
    methodChannel = channel
    channel.setMethodCallHandler { call, result ->
      handleMethodCall(call, result)
    }
  }

  override fun onDestroy() {
    ioExecutor.shutdownNow()
    super.onDestroy()
  }

  private fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "consumePendingExternalFiles" -> {
        val out = synchronized(pendingLock) {
          externalFilesConsumed = true
          val copy = pendingExternalPaths.toList()
          pendingExternalPaths.clear()
          copy
        }
        result.success(out)
      }

      "openExternalUrl" -> {
        val rawUrl = call.argument<String>("url")?.trim().orEmpty()
        result.success(openExternalUrl(rawUrl))
      }

      "pickSaveFile" -> startPickSaveFile(call, result)

      "hasSaveTarget" -> {
        val path = call.argument<String>("path").orEmpty()
        result.success(safFileTargets.containsKey(normPathKey(path)))
      }

      "commitExportedFile" -> {
        val path = call.argument<String>("path")?.trim().orEmpty()
        commitExportedFile(path, result)
      }

      "pickSaveDirectory" -> startPickSaveDirectory(result)

      "commitExportedDirectory" -> {
        val dirPath = call.argument<String>("dirPath")?.trim().orEmpty()
        commitExportedDirectory(dirPath, result)
      }

      "printPdfFile" -> {
        val path = call.argument<String>("filePath")?.trim().orEmpty()
        val jobName = call.argument<String>("jobName")?.trim().orEmpty()
        val pageCount = call.argument<Number>("pageCount")?.toInt() ?: PrintDocumentInfo.PAGE_COUNT_UNKNOWN
        printPdfFile(path, jobName, pageCount, result)
      }

      "shareFile" -> {
        val path = call.argument<String>("path")?.trim().orEmpty()
        val mime = call.argument<String>("mimeType")
        val subject = call.argument<String>("subject")
        result.success(shareFiles(listOf(path), mime, subject))
      }

      "shareFiles" -> {
        val paths = call.argument<List<String>>("paths").orEmpty()
        val mime = call.argument<String>("mimeType")
        val subject = call.argument<String>("subject")
        result.success(shareFiles(paths, mime, subject))
      }

      // Desktop-specific methods handled cleanly on Android
      "setTitle", "setDirty", "toggleFullscreen", "forceClose" -> result.success(true)
      "openFolder" -> result.success(false)
      "ocrDetectOrientation" -> result.success(mapOf("ok" to false))

      else -> result.notImplemented()
    }
  }

  private fun handleIncomingIntent(intent: Intent?, notifyIfConsumed: Boolean) {
    if (intent == null) return
    val uris = mutableListOf<Uri>()
    when (intent.action) {
      Intent.ACTION_VIEW -> {
        intent.data?.let { uris.add(it) }
        intent.clipData?.let { clip ->
          for (i in 0 until clip.itemCount) {
            clip.getItemAt(i)?.uri?.let { uris.add(it) }
          }
        }
      }
      Intent.ACTION_SEND -> {
        @Suppress("DEPRECATION")
        val streamUri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)
        streamUri?.let { uris.add(it) }
      }
      Intent.ACTION_SEND_MULTIPLE -> {
        @Suppress("DEPRECATION")
        val list = intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
        list?.let { uris.addAll(it) }
      }
    }
    if (uris.isEmpty()) return

    val distinctUris = uris.distinct()
    val intentMime = intent.type
    ioExecutor.execute {
      val importedPaths = mutableListOf<String>()
      for (uri in distinctUris) {
        val copied = copyIncomingUriToInbox(uri, intentMime)
        if (copied != null) {
          importedPaths.add(copied)
        }
      }
      if (importedPaths.isEmpty()) return@execute

      var shouldPushNow = false
      synchronized(pendingLock) {
        if (externalFilesConsumed || notifyIfConsumed) {
          shouldPushNow = methodChannel != null
          if (!shouldPushNow) {
            pendingExternalPaths.addAll(importedPaths)
          }
        } else {
          pendingExternalPaths.addAll(importedPaths)
        }
      }
      if (shouldPushNow) {
        mainHandler.post {
          val ch = methodChannel
          if (ch != null) {
            ch.invokeMethod("openExternalFiles", mapOf("paths" to importedPaths))
          } else {
            synchronized(pendingLock) {
              pendingExternalPaths.addAll(importedPaths)
            }
          }
        }
      }
    }
  }

  private fun copyIncomingUriToInbox(uri: Uri, fallbackMime: String?): String? {
    return try {
      if (uri.scheme.equals("file", ignoreCase = true)) {
        val rawPath = uri.path ?: return null
        val srcFile = File(rawPath)
        if (!srcFile.exists() || !srcFile.isFile) return null
        val inboxDir = File(
          filesDir,
          "inbox/${System.currentTimeMillis()}_${seq.incrementAndGet()}",
        ).apply { mkdirs() }
        val safeName = sanitizeFileName(srcFile.name, "pdf")
        val dest = File(inboxDir, safeName)
        srcFile.inputStream().use { input ->
          FileOutputStream(dest).use { output ->
            input.copyTo(output)
          }
        }
        return dest.absolutePath
      }

      val resolvedMime = contentResolver.getType(uri) ?: fallbackMime
      var displayName = queryDisplayName(uri)
      if (displayName.isNullOrBlank()) {
        displayName = uri.lastPathSegment?.substringAfterLast('/')
      }
      val extHint = when {
        resolvedMime.equals("application/pdf", ignoreCase = true) -> "pdf"
        displayName?.lowercase(Locale.ROOT)?.endsWith(".ofd") == true -> "ofd"
        else -> "pdf"
      }
      val safeName = sanitizeFileName(displayName ?: "document.$extHint", extHint)
      val inboxDir = File(
        filesDir,
        "inbox/${System.currentTimeMillis()}_${seq.incrementAndGet()}",
      ).apply { mkdirs() }
      val dest = File(inboxDir, safeName)
      contentResolver.openInputStream(uri)?.use { input ->
        FileOutputStream(dest).use { output ->
          input.copyTo(output)
        }
      } ?: return null
      dest.absolutePath
    } catch (_: Exception) {
      null
    }
  }

  private fun startPickSaveFile(call: MethodCall, result: MethodChannel.Result) {
    if (pendingSaveResult != null) {
      result.success(null)
      return
    }
    val ext = call.argument<String>("ext")?.trim()?.trimStart('.')?.lowercase(Locale.ROOT)
      ?.takeIf { it.isNotEmpty() } ?: "pdf"
    val rawName = call.argument<String>("fileName")?.trim().orEmpty()
    val safeName = sanitizeFileName(if (rawName.isNotEmpty()) rawName else "document.$ext", ext)

    pendingSaveResult = result
    pendingSaveSuggestedName = safeName
    pendingSaveExt = ext

    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
      addCategory(Intent.CATEGORY_OPENABLE)
      type = mimeForExtension(ext)
      putExtra(Intent.EXTRA_TITLE, safeName)
    }
    try {
      startActivityForResult(intent, REQ_CREATE_DOCUMENT)
    } catch (_: Exception) {
      pendingSaveResult = null
      result.success(null)
    }
  }

  private fun startPickSaveDirectory(result: MethodChannel.Result) {
    if (pendingDirResult != null) {
      result.success(null)
      return
    }
    pendingDirResult = result
    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
      addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
    }
    try {
      startActivityForResult(intent, REQ_OPEN_DOCUMENT_TREE)
    } catch (_: Exception) {
      pendingDirResult = null
      result.success(null)
    }
  }

  @Suppress("DEPRECATION")
  override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
    if (requestCode == REQ_CREATE_DOCUMENT) {
      val res = pendingSaveResult
      pendingSaveResult = null
      if (res == null) return
      val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
      if (uri == null) {
        res.success(null)
        return
      }
      val displayName = sanitizeFileName(
        queryDisplayName(uri) ?: pendingSaveSuggestedName,
        pendingSaveExt,
      )
      val stagingDir = File(
        cacheDir,
        "saf_staging/${System.currentTimeMillis()}_${seq.incrementAndGet()}",
      ).apply { mkdirs() }
      val stagingFile = File(stagingDir, displayName)
      val target = SafFileTarget(uri = uri, displayName = displayName)
      safFileTargets[normPathKey(stagingFile.absolutePath)] = target
      res.success(stagingFile.absolutePath)
      return
    }

    if (requestCode == REQ_OPEN_DOCUMENT_TREE) {
      val res = pendingDirResult
      pendingDirResult = null
      if (res == null) return
      val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
      if (uri == null) {
        res.success(null)
        return
      }
      val stagingDir = File(
        cacheDir,
        "saf_tree/${System.currentTimeMillis()}_${seq.incrementAndGet()}",
      ).apply { mkdirs() }
      safDirTargets[normPathKey(stagingDir.absolutePath)] = uri
      res.success(stagingDir.absolutePath)
      return
    }

    super.onActivityResult(requestCode, resultCode, data)
  }

  private fun commitExportedFile(path: String, result: MethodChannel.Result) {
    if (path.isEmpty()) {
      result.success(false)
      return
    }
    val key = normPathKey(path)
    val target = safFileTargets[key]
    if (target == null) {
      result.success(false)
      return
    }
    val srcFile = File(path)
    if (!srcFile.exists() || !srcFile.isFile) {
      result.success(false)
      return
    }
    ioExecutor.execute {
      val ok = writeFileToSafUri(srcFile, target.uri)
      mainHandler.post { result.success(ok) }
    }
  }

  private fun commitExportedDirectory(dirPath: String, result: MethodChannel.Result) {
    if (dirPath.isEmpty()) {
      result.success(false)
      return
    }
    val key = normPathKey(dirPath)
    val treeUri = safDirTargets[key]
    if (treeUri == null) {
      // The default app exports directory needs no SAF transfer.
      val stagingRoot = normPathKey(File(cacheDir, "saf_tree").path)
      result.success(!key.startsWith(stagingRoot + File.separator))
      return
    }
    val srcDir = File(dirPath)
    if (!srcDir.exists() || !srcDir.isDirectory) {
      result.success(false)
      return
    }
    ioExecutor.execute {
      val ok = copyDirectoryToSafTree(srcDir, treeUri)
      mainHandler.post { result.success(ok) }
    }
  }

  private fun writeFileToSafUri(srcFile: File, destUri: Uri): Boolean {
    return try {
      val outStream = try {
        contentResolver.openOutputStream(destUri, "wt")
      } catch (_: Exception) {
        contentResolver.openOutputStream(destUri, "w")
      } ?: contentResolver.openOutputStream(destUri)
      if (outStream == null) return false

      outStream.use { out ->
        FileInputStream(srcFile).use { input ->
          input.copyTo(out)
        }
        out.flush()
      }
      true
    } catch (_: Exception) {
      false
    }
  }

  private fun copyDirectoryToSafTree(srcDir: File, treeUri: Uri): Boolean {
    return try {
      val rootDocId = DocumentsContract.getTreeDocumentId(treeUri)
      val rootDocUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, rootDocId)
      copyDirRecursiveToSaf(srcDir, treeUri, rootDocUri)
    } catch (_: Exception) {
      false
    }
  }

  private fun copyDirRecursiveToSaf(dir: File, treeUri: Uri, parentDocUri: Uri): Boolean {
    val children = dir.listFiles() ?: return true
    var allOk = true
    for (child in children) {
      if (child.isDirectory) {
        val subUri = DocumentsContract.createDocument(
          contentResolver,
          parentDocUri,
          DocumentsContract.Document.MIME_TYPE_DIR,
          child.name,
        )
        if (subUri == null || !copyDirRecursiveToSaf(child, treeUri, subUri)) {
          allOk = false
        }
      } else if (child.isFile) {
        val ext = child.extension.lowercase(Locale.ROOT)
        val mime = mimeForExtension(ext)
        val docUri = DocumentsContract.createDocument(
          contentResolver,
          parentDocUri,
          mime,
          child.name,
        )
        if (docUri == null || !writeFileToSafUri(child, docUri)) {
          allOk = false
        }
      }
    }
    return allOk
  }

  private fun printPdfFile(
    path: String,
    jobName: String,
    pageCount: Int,
    result: MethodChannel.Result,
  ) {
    val src = File(path)
    if (!src.exists() || !src.isFile) {
      result.success(mapOf("ok" to false, "error" to "待打印的 PDF 文件不存在"))
      return
    }
    val pm = getSystemService(PRINT_SERVICE) as? PrintManager
    if (pm == null) {
      result.success(mapOf("ok" to false, "error" to "系统打印服务不可用"))
      return
    }
    val printDir = File(cacheDir, "print_jobs").apply { mkdirs() }
    val copiedFile = File(printDir, "print_${System.currentTimeMillis()}_${seq.incrementAndGet()}.pdf")
    try {
      FileInputStream(src).use { input ->
        FileOutputStream(copiedFile).use { output ->
          input.copyTo(output)
        }
      }
    } catch (e: Exception) {
      copiedFile.delete()
      result.success(mapOf("ok" to false, "error" to "准备打印文件失败: ${e.message}"))
      return
    }

    val safeJob = jobName.ifEmpty { "PDF 文档打印" }
    val adapter = object : PrintDocumentAdapter() {
      override fun onLayout(
        oldAttributes: PrintAttributes?,
        newAttributes: PrintAttributes?,
        cancellationSignal: CancellationSignal?,
        callback: LayoutResultCallback?,
        extras: Bundle?,
      ) {
        if (cancellationSignal?.isCanceled == true) {
          callback?.onLayoutCancelled()
          return
        }
        val builder = PrintDocumentInfo.Builder(safeJob)
          .setContentType(PrintDocumentInfo.CONTENT_TYPE_DOCUMENT)
        if (pageCount > 0) {
          builder.setPageCount(pageCount)
        } else {
          builder.setPageCount(PrintDocumentInfo.PAGE_COUNT_UNKNOWN)
        }
        callback?.onLayoutFinished(builder.build(), true)
      }

      override fun onWrite(
        pages: Array<out PageRange>?,
        destination: ParcelFileDescriptor?,
        cancellationSignal: CancellationSignal?,
        callback: WriteResultCallback?,
      ) {
        if (destination == null) {
          callback?.onWriteFailed("打印目标描述符为空")
          return
        }
        try {
          FileInputStream(copiedFile).use { input ->
            FileOutputStream(destination.fileDescriptor).use { output ->
              val buf = ByteArray(16 * 1024)
              while (true) {
                if (cancellationSignal?.isCanceled == true) {
                  callback?.onWriteCancelled()
                  return
                }
                val read = input.read(buf)
                if (read <= 0) break
                output.write(buf, 0, read)
              }
              output.flush()
            }
          }
          callback?.onWriteFinished(arrayOf(PageRange.ALL_PAGES))
        } catch (e: Exception) {
          callback?.onWriteFailed(e.message ?: "写入打印数据失败")
        }
      }

      override fun onFinish() {
        copiedFile.delete()
        super.onFinish()
      }
    }

    try {
      pm.print(safeJob, adapter, PrintAttributes.Builder().build())
      result.success(mapOf("ok" to true))
    } catch (e: Exception) {
      copiedFile.delete()
      result.success(mapOf("ok" to false, "error" to "启动系统打印失败: ${e.message}"))
    }
  }

  private fun shareFiles(paths: List<String>, mimeType: String?, subject: String?): Boolean {
    val uris = ArrayList<Uri>()
    var detectedExt = ""
    val authority = "${packageName}.fileprovider"

    for (rawPath in paths) {
      val trimmed = rawPath.trim()
      if (trimmed.isEmpty()) continue
      val srcFile = File(trimmed)
      if (!srcFile.exists() || !srcFile.isFile) continue
      if (detectedExt.isEmpty()) {
        detectedExt = srcFile.extension.lowercase(Locale.ROOT)
      }
      val uri = try {
        FileProvider.getUriForFile(this, authority, srcFile)
      } catch (_: Exception) {
        // Fallback into app cache shared folder when file lives outside declared FileProvider roots
        try {
          val sharedDir = File(
            cacheDir,
            "shared/${seq.incrementAndGet()}",
          ).apply { mkdirs() }
          val copy = File(sharedDir, srcFile.name)
          FileInputStream(srcFile).use { input ->
            FileOutputStream(copy).use { output ->
              input.copyTo(output)
            }
          }
          FileProvider.getUriForFile(this, authority, copy)
        } catch (_: Exception) {
          null
        }
      }
      if (uri != null) uris.add(uri)
    }

    if (uris.isEmpty()) return false
    val resolvedMime = mimeType?.takeIf { it.isNotBlank() }
      ?: if (uris.size == 1 && detectedExt.isNotEmpty()) {
        mimeForExtension(detectedExt)
      } else {
        "*/*"
      }

    val intent = if (uris.size == 1) {
      Intent(Intent.ACTION_SEND).apply {
        type = resolvedMime
        putExtra(Intent.EXTRA_STREAM, uris.first())
      }
    } else {
      Intent(Intent.ACTION_SEND_MULTIPLE).apply {
        type = resolvedMime
        putParcelableArrayListExtra(Intent.EXTRA_STREAM, uris)
      }
    }
    if (!subject.isNullOrBlank()) {
      intent.putExtra(Intent.EXTRA_SUBJECT, subject)
    }
    intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

    return try {
      val chooser = Intent.createChooser(intent, subject ?: "分享文件")
      startActivity(chooser)
      true
    } catch (_: Exception) {
      false
    }
  }

  private fun openExternalUrl(rawUrl: String): Boolean {
    if (rawUrl.isEmpty()) return false
    val uri = Uri.parse(rawUrl)
    val scheme = uri.scheme?.lowercase(Locale.ROOT).orEmpty()
    if (scheme !in setOf("http", "https", "mailto")) {
      return false
    }
    return try {
      startActivity(Intent(Intent.ACTION_VIEW, uri))
      true
    } catch (_: Exception) {
      false
    }
  }

  private fun queryDisplayName(uri: Uri): String? {
    return try {
      contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
        val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
        if (idx >= 0 && c.moveToFirst()) c.getString(idx) else null
      }
    } catch (_: Exception) {
      null
    }
  }

  private fun sanitizeFileName(raw: String, defaultExt: String): String {
    val cleaned = raw
      .replace(Regex("[/\\\\:*?\"<>|\\r\\n\\t]"), "_")
      .trim()
      .ifEmpty { "document" }
    val cleanExt = defaultExt.trim().trimStart('.').lowercase(Locale.ROOT)
    return if (cleanExt.isNotEmpty() &&
      !cleaned.lowercase(Locale.ROOT).endsWith(".$cleanExt") &&
      !cleaned.contains('.')
    ) {
      "$cleaned.$cleanExt"
    } else {
      cleaned
    }
  }

  private fun mimeForExtension(ext: String): String {
    return when (ext.lowercase(Locale.ROOT)) {
      "pdf" -> "application/pdf"
      "ofd" -> "application/ofd"
      "png" -> "image/png"
      "jpg", "jpeg" -> "image/jpeg"
      "txt" -> "text/plain"
      "md" -> "text/markdown"
      else -> MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.lowercase(Locale.ROOT))
        ?: "application/octet-stream"
    }
  }

  private fun normPathKey(rawPath: String): String {
    return try {
      File(rawPath).canonicalPath
    } catch (_: Exception) {
      File(rawPath).absolutePath
    }
  }
}

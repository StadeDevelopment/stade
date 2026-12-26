package dev.stade.ui

import dev.stade.media.pictureFormat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.awt.FileDialog
import java.awt.Frame
import java.awt.Toolkit
import java.awt.datatransfer.DataFlavor
import java.awt.datatransfer.Transferable
import java.awt.datatransfer.UnsupportedFlavorException
import java.awt.image.BufferedImage
import java.io.ByteArrayInputStream
import java.io.File
import javax.imageio.ImageIO
import javax.swing.SwingUtilities

actual suspend fun saveImageToGallery(bytes: ByteArray, suggestedName: String): Boolean =
    withContext(Dispatchers.IO) {
        runCatching {
            val ext = pictureFormat(bytes).extension
            val defaultName = "stade_" + System.currentTimeMillis() + "." + ext
            val chosen = askUserForSaveLocation(defaultName) ?: return@withContext false
            val finalFile =
                if (chosen.extension.isNotEmpty()) chosen
                else File(chosen.parentFile, chosen.name + "." + ext)
            finalFile.parentFile?.mkdirs()
            finalFile.writeBytes(bytes)
            true
        }.getOrDefault(false)
    }

private fun askUserForSaveLocation(defaultName: String): File? {
    val ref = java.util.concurrent.atomic.AtomicReference<File?>(null)
    val task = Runnable {
        val parent: Frame? = Frame.getFrames().firstOrNull { it.isShowing }
        val dialog = FileDialog(parent, dev.stade.ui.i18n.I18n.current.saveMediaDialogTitle, FileDialog.SAVE)
        dialog.file = defaultName
        val home = System.getProperty("user.home")
        if (home != null) {
            val pictures = File(home, "Pictures")
            val downloads = File(home, "Downloads")
            dialog.directory = when {
                pictures.isDirectory -> pictures.absolutePath
                downloads.isDirectory -> downloads.absolutePath
                else -> home
            }
        }
        dialog.isVisible = true
        val dir = dialog.directory
        val name = dialog.file
        if (dir != null && name != null) {
            ref.set(File(dir, name))
        }
    }
    if (SwingUtilities.isEventDispatchThread()) {
        task.run()
    } else {
        SwingUtilities.invokeAndWait(task)
    }
    return ref.get()
}

actual suspend fun copyImageToClipboard(bytes: ByteArray): Boolean =
    withContext(Dispatchers.IO) {
        runCatching {
            val image: BufferedImage = ImageIO.read(ByteArrayInputStream(bytes)) ?: return@withContext false
            val transferable = object : Transferable {
                override fun getTransferDataFlavors() = arrayOf(DataFlavor.imageFlavor)
                override fun isDataFlavorSupported(flavor: DataFlavor): Boolean =
                    flavor == DataFlavor.imageFlavor
                override fun getTransferData(flavor: DataFlavor): Any {
                    if (flavor != DataFlavor.imageFlavor) throw UnsupportedFlavorException(flavor)
                    return image
                }
            }
            Toolkit.getDefaultToolkit().systemClipboard.setContents(transferable, null)
            true
        }.getOrDefault(false)
    }

actual suspend fun openVideoExternally(bytes: ByteArray): Boolean =
    withContext(Dispatchers.IO) {
        runCatching {
            if (!java.awt.Desktop.isDesktopSupported()) return@withContext false
            val desktop = java.awt.Desktop.getDesktop()
            if (!desktop.isSupported(java.awt.Desktop.Action.OPEN)) return@withContext false
            val dir = File(System.getProperty("java.io.tmpdir"), "stade_videos").apply { mkdirs() }
            val file = File(dir, "stade_" + System.currentTimeMillis() + ".mp4")
            file.writeBytes(bytes)
            desktop.open(file)
            true
        }.getOrDefault(false)
    }


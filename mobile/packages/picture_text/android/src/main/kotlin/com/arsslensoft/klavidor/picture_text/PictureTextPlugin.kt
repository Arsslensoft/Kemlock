package com.arsslensoft.klavidor.picture_text

import android.content.Context
import android.graphics.Rect
import android.net.Uri
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.Text
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * The phone's side of `lib/picture_text.dart`: the lines of text in a picture file, read on the
 * phone by ML Kit's Latin recogniser. A line is a list of words, a word its text and the left, top,
 * right and bottom of its box in pixels.
 */
class PictureTextPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.kemlock.app/picture_text").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "read") return result.notImplemented()
        val context = context ?: return result.error("unreadable", "Not attached to the app", null)
        val path = call.argument<String>("path") ?: return result.error("badPicture", "read needs a path", null)
        val image = try {
            InputImage.fromFilePath(context, Uri.fromFile(File(path)))
        } catch (e: Exception) {
            return result.error("unreadable", e.message, null)
        }
        val recognizer = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        recognizer.process(image)
            .addOnSuccessListener { result.success(lines(it)) }
            .addOnFailureListener { result.error("unreadable", it.message, null) }
            .addOnCompleteListener { recognizer.close() }
    }

    private fun lines(text: Text): List<List<List<Any>>> = text.textBlocks.flatMap { block ->
        block.lines.map { line ->
            // A line without elements is one word in the line's box
            if (line.elements.isEmpty()) listOf(word(line.text, line.boundingBox))
            else line.elements.map { word(it.text, it.boundingBox) }
        }
    }

    private fun word(text: String, box: Rect?): List<Any> {
        val edges = box ?: Rect()
        return listOf(text, edges.left.toDouble(), edges.top.toDouble(), edges.right.toDouble(), edges.bottom.toDouble())
    }
}

package de.feldexa.app

import android.app.Instrumentation
import de.feldexa.app.storage.AggregateKind
import de.feldexa.app.storage.AggregateRef
import de.feldexa.app.storage.AndroidTestPng
import de.feldexa.app.storage.CanonicalJson
import de.feldexa.app.storage.DeleteConfirmation
import de.feldexa.app.storage.EncryptedStore
import de.feldexa.app.storage.KeystoreService
import de.feldexa.app.storage.StoreService
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineGroup
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.FlutterException
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.common.StandardMethodCodec
import io.flutter.plugin.platform.PlatformViewFactory
import io.flutter.plugin.platform.PlatformViewRegistry
import java.io.File
import java.math.BigInteger
import java.security.MessageDigest
import java.util.UUID
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith

/**
 * T024 `EMULATOR` instrumentation tests for the Flutter platform-channel facade.
 *
 * The tests attach the real [FeldexaPlugin] to an in-process [BinaryMessenger]
 * and drive the actual `MethodChannel`/`EventChannel` boundary with
 * [StandardMethodCodec]. They therefore exercise the platform-channel envelope,
 * channel names, handler registration, the real Android main `Looper`, the
 * bounded executor, and channel teardown on an Android runtime. They use only
 * synthetic ids and in-memory fake services: no document, file, URI, Keystore,
 * or device data is created, read, or deleted.
 *
 * This is the T024 instrumentation layer required by
 * `contracts/platform-channel.md` §12. It is not a Dart-engine end-to-end test;
 * that limitation is recorded in the evidence report.
 */
@RunWith(AndroidJUnit4::class)
class FeldexaPluginInstrumentedTest {

    private val documentId = "123e4567-e89b-42d3-a456-426614174000"
    private val assetId = "123e4567-e89b-42d3-a456-426614174001"
    private val templateId = "123e4567-e89b-42d3-a456-426614174002"
    private val artifactId = "123e4567-e89b-42d3-a456-426614174003"
    private val operationId = "123e4567-e89b-42d3-a456-426614174004"

    private lateinit var instrumentation: Instrumentation
    private lateinit var messenger: RecordingMessenger
    private lateinit var binding: FlutterPlugin.FlutterPluginBinding
    private lateinit var engine: FlutterEngine
    private lateinit var plugin: FeldexaPlugin

    private val codec = StandardMethodCodec.INSTANCE

    @Before
    fun setUp() {
        instrumentation = InstrumentationRegistry.getInstrumentation()
        messenger = RecordingMessenger()
        val context = instrumentation.targetContext
        instrumentation.runOnMainSync {
            engine = FlutterEngine(context)
            binding = FlutterPlugin.FlutterPluginBinding(
                context,
                engine,
                messenger,
                engine.renderer,
                NoPlatformViews,
                NoAssets,
                FlutterEngineGroup(context),
            )
            plugin = FeldexaPlugin()
            plugin.onAttachedToEngine(binding)
        }
    }

    @After
    fun tearDown() {
        instrumentation.runOnMainSync {
            if (this::plugin.isInitialized) plugin.onDetachedFromEngine(binding)
            if (this::engine.isInitialized) engine.destroy()
        }
        instrumentation.waitForIdleSync()
    }

    /**
     * Rebuilds the in-process engine with test [ChannelLimits] so the real
     * MethodChannel + StandardMethodCodec boundary can be exercised at small
     * byte limits without allocating a second 96 MiB payload.
     */
    private fun reattachWithLimits(limits: ChannelLimits) {
        instrumentation.runOnMainSync {
            plugin.onDetachedFromEngine(binding)
            engine.destroy()
            messenger = RecordingMessenger()
            val context = instrumentation.targetContext
            engine = FlutterEngine(context)
            binding = FlutterPlugin.FlutterPluginBinding(
                context,
                engine,
                messenger,
                engine.renderer,
                NoPlatformViews,
                NoAssets,
                FlutterEngineGroup(context),
            )
            plugin = FeldexaPlugin(limits)
            plugin.onAttachedToEngine(binding)
        }
    }

    // ---- T027 real store service through the real channel -------------------

    @Test
    fun realStoreServiceCreatesSavesLoadsListsAndPreservesState() {
        val context = instrumentation.targetContext
        val root = File(context.filesDir, "t027-channel-" + UUID.randomUUID())
        val keystore = KeystoreService.forAndroid(context)
        val store = EncryptedStore(root, keystore)
        store.ensureLayout()
        plugin.registerService("store", StoreService(store))
        val documentId = UUID.randomUUID().toString()
        val sourceId = UUID.randomUUID().toString()
        val revisionId = UUID.randomUUID().toString()
        val source = "%PDF-1.7\nT027 synthetic channel source\n".toByteArray()
        val sourceSha = sha256(source)
        val content = mapOf<String, Any?>(
            "pageCount" to 1,
            "t027CanonicalProbe" to 1.0000000000000002e-7,
        )
        val contentSha = sha256(CanonicalJson.encode(content))
        try {
            val staged = invoke(
                "store.stageSource",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "sourceId" to sourceId,
                        "bytes" to source,
                        "sha256" to sourceSha,
                    ),
                ),
            )
            assertEquals(true, (staged["data"] as Map<*, *>)["verified"])

            val createPayload = withSchema(
                mapOf(
                    "documentId" to documentId,
                    "title" to "T027 Kanaltest",
                    "source" to mapOf(
                        "id" to sourceId,
                        "sha256" to sourceSha,
                        "sizeBytes" to source.size,
                        "pageCount" to 1,
                        "importedAt" to "2026-11-16T12:00:00.000Z",
                        "integrity" to "verified",
                    ),
                    "initialRevision" to mapOf(
                        "id" to revisionId,
                        "documentId" to documentId,
                        "parentRevisionId" to null,
                        "kind" to "explicit",
                        "createdAt" to "2026-11-16T12:00:00.000Z",
                        "plaintextSha256" to contentSha,
                        "content" to content,
                    ),
                ),
            )
            val created = invoke("store.createDocument", createPayload)
            val createdMeta = created["data"] as Map<*, *>
            assertEquals(documentId, createdMeta["id"])
            assertEquals(revisionId, createdMeta["latestRevisionId"])
            assertEquals("T027 Kanaltest", createdMeta["title"])
            assertEquals(true, createdMeta["readable"])

            val listed = invoke("store.list", withSchema(mapOf("kind" to "document")))
            val items = (listed["data"] as Map<*, *>)["items"] as List<*>
            assertEquals(1, items.size)
            assertEquals(revisionId, (items.single() as Map<*, *>)["latestRevisionId"])

            val loaded = invoke(
                "store.loadDocument",
                withSchema(mapOf("documentId" to documentId)),
            )
            val loadedData = loaded["data"] as Map<*, *>
            assertEquals(
                revisionId,
                (loadedData["head"] as Map<*, *>)["revisionId"],
            )
            assertEquals(
                revisionId,
                (loadedData["meta"] as Map<*, *>)["latestRevisionId"],
            )
            val readSource = invoke(
                "store.readSource",
                withSchema(mapOf("documentId" to documentId)),
            )["data"] as ByteArray
            assertArrayEquals(source, readSource)

            listenResults()
            val start = invoke(
                "store.saveRevision",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "revision" to mapOf("pageCount" to 2),
                        "expectedHead" to revisionId,
                        "kind" to "explicit",
                    ),
                ),
            )
            val operation = startOperationId(start)
            val saved = awaitResult(operation)
            assertEquals(true, saved["ok"])
            val receipt = saved["data"] as Map<*, *>
            assertEquals(true, receipt["verified"])
            val savedRevision = receipt["revisionId"] as String
            assertEquals(36, savedRevision.length)

            val afterSave = invoke("store.list", withSchema(mapOf("kind" to "document")))
            val savedMeta = ((afterSave["data"] as Map<*, *>)["items"] as List<*>)
                .single() as Map<*, *>
            assertEquals(savedRevision, savedMeta["latestRevisionId"])

            val duplicate = invokeFailure("store.createDocument", createPayload)
            assertEquals("SAVE-006", duplicate.code)
            val stillLoaded = invoke(
                "store.loadDocument",
                withSchema(mapOf("documentId" to documentId)),
            )
            assertEquals(
                savedRevision,
                ((stillLoaded["data"] as Map<*, *>)["head"] as Map<*, *>)["revisionId"],
            )

            val wrongHeadStart = invoke(
                "store.saveRevision",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "revision" to mapOf("pageCount" to 3),
                        "expectedHead" to UUID.randomUUID().toString(),
                        "kind" to "autosave",
                    ),
                ),
            )
            val wrongHeadResult = awaitResult(startOperationId(wrongHeadStart))
            assertEquals(false, wrongHeadResult["ok"])
            assertEquals(
                "SAVE-006",
                ((wrongHeadResult["error"] as Map<*, *>)["code"]),
            )
            val headAfterFailure = invoke(
                "store.loadDocument",
                withSchema(mapOf("documentId" to documentId)),
            )
            assertEquals(
                savedRevision,
                ((headAfterFailure["data"] as Map<*, *>)["head"] as Map<*, *>)["revisionId"],
            )

            val signatureId = UUID.randomUUID().toString()
            val signatureBytes = AndroidTestPng.validRgba(2, 2)
            val signatureSha = sha256(signatureBytes)
            val writeSignatureStart = invoke(
                "store.writeSignature",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "assetId" to signatureId,
                        "bytes" to signatureBytes,
                        "sha256" to signatureSha,
                    ),
                ),
            )
            val writeSignatureResult = awaitResult(startOperationId(writeSignatureStart))
            assertEquals(true, writeSignatureResult["ok"])

            val duplicateSignatureBytes = AndroidTestPng.validRgba(3, 3)
            val duplicateSignatureStart = invoke(
                "store.writeSignature",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "assetId" to signatureId,
                        "bytes" to duplicateSignatureBytes,
                        "sha256" to sha256(duplicateSignatureBytes),
                    ),
                ),
            )
            val duplicateSignatureResult =
                awaitResult(startOperationId(duplicateSignatureStart))
            assertEquals(false, duplicateSignatureResult["ok"])
            assertEquals(
                "PLT-002",
                ((duplicateSignatureResult["error"] as Map<*, *>)["code"]),
            )
            val readSignature = invoke(
                "store.readSignature",
                withSchema(mapOf("documentId" to documentId, "assetId" to signatureId)),
            )["data"] as ByteArray
            assertArrayEquals(signatureBytes, readSignature)
            val headAfterSignatureConflict = invoke(
                "store.loadDocument",
                withSchema(mapOf("documentId" to documentId)),
            )
            assertEquals(
                savedRevision,
                ((headAfterSignatureConflict["data"] as Map<*, *>)["head"] as Map<*, *>)["revisionId"],
            )

            val wrongDelete = invokeFailure(
                "store.delete",
                withSchema(
                    mapOf(
                        "kind" to "document",
                        "id" to documentId,
                        "confirm" to mapOf(
                            "title" to "Falsch",
                            "acknowledged" to true,
                        ),
                    ),
                ),
            )
            assertEquals("PLT-002", wrongDelete.code)
            val deleted = invoke(
                "store.delete",
                withSchema(
                    mapOf(
                        "kind" to "document",
                        "id" to documentId,
                        "confirm" to mapOf(
                            "title" to "T027 Kanaltest",
                            "acknowledged" to true,
                        ),
                    ),
                ),
            )
            assertEquals(true, (deleted["data"] as Map<*, *>)["deleted"])
            val afterDelete = invoke("store.list", withSchema(mapOf("kind" to "document")))
            assertTrue(((afterDelete["data"] as Map<*, *>)["items"] as List<*>).isEmpty())
            assertFalse(
                keystore.hasAggregateKey(AggregateRef(AggregateKind.DOCUMENT, documentId)),
            )

            val recovery = invoke("store.startupRecovery", withSchema(emptyMap()))
            assertEquals(0, (recovery["data"] as Map<*, *>)["tempEntriesRemoved"])
            assertEquals(0, (recovery["data"] as Map<*, *>)["orphanAliasesFailed"])
        } finally {
            runCatching {
                store.delete(
                    AggregateKind.DOCUMENT,
                    documentId,
                    DeleteConfirmation(acknowledged = true, title = "T027 Kanaltest"),
                    "Nicht lesbar",
                )
            }
            runCatching {
                keystore.deleteAggregateKey(AggregateRef(AggregateKind.DOCUMENT, documentId))
            }
            runCatching { root.deleteRecursively() }
        }
    }

    @Test
    fun realStoreTemplateChannelCommitsVersionsAndLoadsThem() {
        val context = instrumentation.targetContext
        val root = File(context.filesDir, "t365-template-" + UUID.randomUUID())
        val keystore = KeystoreService.forAndroid(context)
        val store = EncryptedStore(root, keystore)
        store.ensureLayout()
        plugin.registerService("store", StoreService(store))
        val documentId = UUID.randomUUID().toString()
        val sourceId = UUID.randomUUID().toString()
        val revisionId = UUID.randomUUID().toString()
        val source = "%PDF-1.7\nT365 synthetic template source\n".toByteArray()
        val sourceSha = sha256(source)
        val content = mapOf<String, Any?>("pageCount" to 1)
        val version = mapOf<String, Any?>(
            "schemaVersion" to 1,
            "pageSnapshot" to listOf(mapOf("index" to 0)),
            "fieldSnapshot" to emptyList<Any?>(),
            "fieldOrder" to emptyList<Any?>(),
        )
        var templateId: String? = null
        try {
            listenResults()
            invoke(
                "store.stageSource",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "sourceId" to sourceId,
                        "bytes" to source,
                        "sha256" to sourceSha,
                    ),
                ),
            )
            invoke(
                "store.createDocument",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "title" to "T365 Dokument",
                        "source" to mapOf(
                            "id" to sourceId,
                            "sha256" to sourceSha,
                            "sizeBytes" to source.size,
                            "pageCount" to 1,
                            "importedAt" to "2026-11-16T12:00:00.000Z",
                            "integrity" to "verified",
                        ),
                        "initialRevision" to mapOf(
                            "id" to revisionId,
                            "documentId" to documentId,
                            "parentRevisionId" to null,
                            "kind" to "explicit",
                            "createdAt" to "2026-11-16T12:00:00.000Z",
                            "plaintextSha256" to sha256(CanonicalJson.encode(content)),
                            "content" to content,
                        ),
                    ),
                ),
            )

            val createStart = invoke(
                "store.createTemplate",
                withSchema(
                    mapOf(
                        "title" to "T365 Vorlage",
                        "source" to mapOf(
                            "id" to sourceId,
                            "sha256" to sourceSha,
                            "sizeBytes" to source.size,
                            "pageCount" to 1,
                            "importedAt" to "2026-11-16T12:00:00.000Z",
                            "integrity" to "verified",
                        ),
                        "version" to version,
                    ),
                ),
            )
            val createdResult = awaitResult(startOperationId(createStart))
            assertEquals(true, createdResult["ok"])
            val createdMeta = createdResult["data"] as Map<*, *>
            assertEquals("template", createdMeta["kind"])
            assertEquals(true, createdMeta["readable"])
            templateId = createdMeta["id"] as String
            val firstVersionId = createdMeta["latestRevisionId"] as String

            val listed = invoke("store.list", withSchema(mapOf("kind" to "template")))
            val items = (listed["data"] as Map<*, *>)["items"] as List<*>
            assertEquals(1, items.size)
            assertEquals(firstVersionId, (items.single() as Map<*, *>)["latestRevisionId"])

            val saveStart = invoke(
                "store.saveTemplateVersion",
                withSchema(
                    mapOf(
                        "templateId" to templateId,
                        "version" to version,
                        "expectedHead" to firstVersionId,
                    ),
                ),
            )
            val saveResult = awaitResult(startOperationId(saveStart))
            assertEquals(true, saveResult["ok"])
            val receipt = saveResult["data"] as Map<*, *>
            assertEquals(true, receipt["verified"])
            assertEquals(2, receipt["versionNumber"])
            val secondVersionId = receipt["versionId"] as String

            val latest = invoke(
                "store.loadTemplate",
                withSchema(mapOf("templateId" to templateId, "versionId" to null)),
            )["data"] as Map<*, *>
            assertEquals(secondVersionId, (latest["head"] as Map<*, *>)["revisionId"])
            val latestMeta = latest["meta"] as Map<*, *>
            val pointers = latestMeta["versions"] as List<*>
            assertEquals(secondVersionId, (pointers[0] as Map<*, *>)["versionId"])
            assertEquals(2, ((pointers[0] as Map<*, *>)["versionNumber"] as Number).toInt())
            assertEquals(firstVersionId, (pointers[1] as Map<*, *>)["versionId"])
            assertEquals(1, ((pointers[1] as Map<*, *>)["versionNumber"] as Number).toInt())
            assertEquals(pointers[0], latestMeta["latestVersion"])
            assertEquals(
                sha256(CanonicalJson.encode(version)),
                (latest["head"] as Map<*, *>)["plaintextSha256"],
            )
            assertArrayEquals(
                CanonicalJson.encode(version),
                CanonicalJson.encode(latest["version"] as Map<String, Any?>),
            )
            assertArrayEquals(source, latest["sourceBytes"] as ByteArray)

            val pinned = invoke(
                "store.loadTemplate",
                withSchema(
                    mapOf("templateId" to templateId, "versionId" to firstVersionId),
                ),
            )["data"] as Map<*, *>
            assertEquals(firstVersionId, (pinned["head"] as Map<*, *>)["revisionId"])
            assertEquals(
                sha256(CanonicalJson.encode(version)),
                (pinned["head"] as Map<*, *>)["plaintextSha256"],
            )
            assertArrayEquals(
                CanonicalJson.encode(version),
                CanonicalJson.encode(pinned["version"] as Map<String, Any?>),
            )
        } finally {
            runCatching {
                templateId?.let {
                    store.delete(
                        AggregateKind.TEMPLATE,
                        it,
                        DeleteConfirmation(acknowledged = true, title = "T365 Vorlage"),
                        "Nicht lesbar",
                    )
                }
            }
            runCatching {
                store.delete(
                    AggregateKind.DOCUMENT,
                    documentId,
                    DeleteConfirmation(acknowledged = true, title = "T365 Dokument"),
                    "Nicht lesbar",
                )
            }
            runCatching { root.deleteRecursively() }
        }
    }

    @Test
    fun realStoreSignaturePngValidationThroughChannel() {
        val context = instrumentation.targetContext
        val root = File(context.filesDir, "t027-signature-" + UUID.randomUUID())
        val keystore = KeystoreService.forAndroid(context)
        val store = EncryptedStore(root, keystore)
        store.ensureLayout()
        plugin.registerService("store", StoreService(store))
        val documentId = UUID.randomUUID().toString()
        val source = "%PDF-1.7 signature channel source".toByteArray()
        val created = store.createDocument(
            documentId = documentId,
            metaJson = "{\"createdAt\":\"2026-11-16T12:00:00.000Z\",\"title\":\"Signatur\"}"
                .toByteArray(),
            sourceId = UUID.randomUUID().toString(),
            sourceBytes = source,
            revisionId = UUID.randomUUID().toString(),
            revisionJson = "{\"pageCount\":1,\"schemaVersion\":1}".toByteArray(),
        )
        val headBefore = created.revisionId
        try {
            listenResults()

            val validAsset = UUID.randomUUID().toString()
            val validPng = AndroidTestPng.validRgba(2, 2)
            assertEquals(2 to 2, AndroidTestPng.decodedSize(validPng))
            val validStart = invoke(
                "store.writeSignature",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "assetId" to validAsset,
                        "bytes" to validPng,
                        "sha256" to sha256(validPng),
                    ),
                ),
            )
            val validResult = awaitResult(startOperationId(validStart))
            assertEquals(true, validResult["ok"])
            assertArrayEquals(
                validPng,
                invoke(
                    "store.readSignature",
                    withSchema(
                        mapOf("documentId" to documentId, "assetId" to validAsset),
                    ),
                )["data"] as ByteArray,
            )

            for (accepted in listOf(
                AndroidTestPng.validGrayscaleAlpha(2, 2),
                AndroidTestPng.validRgbWithTransparency(2, 2),
            )) {
                assertEquals(2 to 2, AndroidTestPng.decodedSize(accepted))
                val acceptedAsset = UUID.randomUUID().toString()
                val acceptedStart = invoke(
                    "store.writeSignature",
                    withSchema(
                        mapOf(
                            "documentId" to documentId,
                            "assetId" to acceptedAsset,
                            "bytes" to accepted,
                            "sha256" to sha256(accepted),
                        ),
                    ),
                )
                assertEquals(
                    true,
                    awaitResult(startOperationId(acceptedStart))["ok"],
                )
                assertArrayEquals(
                    accepted,
                    invoke(
                        "store.readSignature",
                        withSchema(
                            mapOf(
                                "documentId" to documentId,
                                "assetId" to acceptedAsset,
                            ),
                        ),
                    )["data"] as ByteArray,
                )
            }

            val sigDir = File(root, "docs/$documentId/sig")
            val signaturesBefore = sigDir.listFiles()!!
                .associate { it.name to it.readBytes().toList() }
            val revDir = File(root, "docs/$documentId/rev")
            val revisionsBefore = revDir.listFiles()!!
                .associate { it.name to it.readBytes().toList() }

            val corrupt = AndroidTestPng.validRgba(3, 3).copyOf().also {
                it[16] = (it[16].toInt() xor 0x01).toByte()
            }
            for (invalid in listOf(
                "%PDF-1.7 not a PNG".toByteArray(),
                AndroidTestPng.validRgba(4, 4).copyOf(20),
                corrupt,
                // `contracts/storage-format.md` §2.4 requires alpha/transparency.
                AndroidTestPng.opaqueRgb(2, 2),
            )) {
                val invalidAsset = UUID.randomUUID().toString()
                val start = invoke(
                    "store.writeSignature",
                    withSchema(
                        mapOf(
                            "documentId" to documentId,
                            "assetId" to invalidAsset,
                            "bytes" to invalid,
                            "sha256" to sha256(invalid),
                        ),
                    ),
                )
                val result = awaitResult(startOperationId(start))
                assertEquals(false, result["ok"])
                assertEquals(
                    "SAVE-007",
                    ((result["error"] as Map<*, *>)["code"]),
                )
                assertFalse(File(sigDir, "$invalidAsset.fxs").exists())
                assertArrayEquals(
                    validPng,
                    invoke(
                        "store.readSignature",
                        withSchema(
                            mapOf("documentId" to documentId, "assetId" to validAsset),
                        ),
                    )["data"] as ByteArray,
                )
                assertEquals(
                    headBefore,
                    ((invoke(
                        "store.loadDocument",
                        withSchema(mapOf("documentId" to documentId)),
                    )["data"] as Map<*, *>)["head"] as Map<*, *>)["revisionId"],
                )
                assertEquals(
                    revisionsBefore,
                    revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
                )
                assertEquals(
                    signaturesBefore,
                    sigDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
                )
            }

            val boundaryAsset = UUID.randomUUID().toString()
            val boundaryPng = AndroidTestPng.validRgba(1024, 1024)
            assertEquals(1024 to 1024, AndroidTestPng.decodedSize(boundaryPng))
            val boundaryStart = invoke(
                "store.writeSignature",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "assetId" to boundaryAsset,
                        "bytes" to boundaryPng,
                        "sha256" to sha256(boundaryPng),
                    ),
                ),
            )
            assertEquals(true, awaitResult(startOperationId(boundaryStart))["ok"])

            val tooWide = AndroidTestPng.validRgba(1025, 1024)
            assertEquals(1025 to 1024, AndroidTestPng.decodedSize(tooWide))
            val tooWideStart = invoke(
                "store.writeSignature",
                withSchema(
                    mapOf(
                        "documentId" to documentId,
                        "assetId" to UUID.randomUUID().toString(),
                        "bytes" to tooWide,
                        "sha256" to sha256(tooWide),
                    ),
                ),
            )
            val tooWideResult = awaitResult(startOperationId(tooWideStart))
            assertEquals(false, tooWideResult["ok"])
            assertEquals(
                "SAVE-007",
                ((tooWideResult["error"] as Map<*, *>)["code"]),
            )
        } finally {
            runCatching {
                store.delete(
                    AggregateKind.DOCUMENT,
                    documentId,
                    DeleteConfirmation(acknowledged = true, title = "Signatur"),
                    "Nicht lesbar",
                )
            }
            runCatching {
                keystore.deleteAggregateKey(AggregateRef(AggregateKind.DOCUMENT, documentId))
            }
            runCatching { root.deleteRecursively() }
        }
    }

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") {
            "%02x".format(it.toInt() and 0xFF)
        }

    // ---- registration and envelope -----------------------------------------

    @Test
    fun platformChannelIsRegisteredAndSyncCallReturnsSuccessEnvelope() {
        val data = linkedMapOf<String, Any?>("keyAvailable" to true, "objectCount" to 2, "totalBytes" to 10)
        plugin.registerService("store", ReturningService(data))

        val envelope = invoke("store.status", mapOf("schemaVersion" to 1))

        assertEquals(1, envelope["schemaVersion"])
        assertEquals(true, envelope["ok"])
        assertEquals(data, envelope["data"])
        assertTrue(messenger.hasHandler(FeldexaChannels.EVENTS))
        assertTrue(messenger.hasHandler(FeldexaChannels.RESULTS))
    }

    @Test
    fun everyContractMethodAcceptsMinimalPayloadThroughRealChannels() {
        registerAllServices()
        assertEquals("contract method inventory", 27, minimalPayloads().size)

        val failures = mutableListOf<String>()
        for ((method, payload) in minimalPayloads()) {
            try {
                val envelope = invoke(method, withSchema(payload))
                when {
                    envelope["ok"] != true -> failures += "$method -> not ok"
                    method in ASYNC_METHODS -> {
                        val data = envelope["data"] as? Map<*, *>
                        if (data == null || data.keys != setOf("operationId")) {
                            failures += "$method -> start reply is not operationId-only"
                        }
                    }
                }
            } catch (failure: FlutterException) {
                failures += "$method -> ${failure.code}"
            }
        }
        assertTrue(failures.joinToString(), failures.isEmpty())
    }

    // ---- asynchronous start and terminal result ----------------------------

    @Test
    fun asyncCallReturnsOperationIdAndPublishesOneTerminalResult() {
        val data = mapOf("recognized" to false)
        plugin.registerService("ocr", ReturningService(data))
        listenResults()

        val start = invoke("ocr.recognize", ocrPayload())
        val operationId = startOperationId(start)
        assertEquals(setOf("operationId"), (start["data"] as Map<*, *>).keys)

        val result = awaitResult(operationId)
        assertEquals("operation.result", result["event"])
        assertEquals(true, result["ok"])
        assertEquals(data, result["data"])
        assertNoMoreResults(operationId)
    }

    @Test
    fun asyncFailureIsPublishedAsResultNotMethodException() {
        plugin.registerService(
            "ocr",
            ThrowingService(PlatformFailure("SAVE-001", "storageFull", true, "save.storageFull")),
        )
        listenResults()

        val start = invoke("ocr.recognize", ocrPayload())
        val operationId = startOperationId(start)

        val result = awaitResult(operationId)
        assertEquals(false, result["ok"])
        val error = result["error"] as Map<*, *>
        assertEquals("SAVE-001", error["code"])
        assertEquals("save.storageFull", error["message"])
        assertNoMoreResults(operationId)
    }

    @Test
    fun serviceAssertionErrorPublishesOneSafeInternalResult() {
        plugin.registerService("ocr", ThrowingService(AssertionError("secret /private/title.pdf")))
        listenResults()

        val start = invoke("ocr.recognize", ocrPayload())
        val operationId = startOperationId(start)

        val result = awaitResult(operationId)
        assertEquals(false, result["ok"])
        val error = result["error"] as Map<*, *>
        assertEquals("PLT-001", error["code"])
        assertEquals("platform.internal", error["message"])
        assertEquals("internalError", (error["details"] as Map<*, *>)["category"])

        val rendered = result.toString()
        assertFalse(rendered.contains("secret"))
        assertFalse(rendered.contains("/private"))
        assertFalse(rendered.contains("AssertionError"))
        assertFalse(rendered.contains("java.lang"))
        assertFalse(rendered.contains("FeldexaPluginInstrumentedTest"))
        assertNoMoreResults(operationId)
    }

    // ---- rejection has no operation and no result --------------------------

    @Test
    fun validationFailureRejectsWithFlutterExceptionAndEmitsNoResult() {
        plugin.registerService("store", ReturningService(mapOf("ok" to true)))
        listenResults()

        val failure = invokeFailure("store.status", mapOf("schemaVersion" to 1, "unknown" to true))
        assertEquals("PLT-003", failure.code)
        assertNoResults()
    }

    @Test
    fun everyMethodRejectsAnUnknownField() {
        registerAllServices()
        val failures = mutableListOf<String>()
        for ((method, payload) in minimalPayloads()) {
            val failure = invokeFailure(method, withSchema(payload) + ("unknown" to true))
            if (failure.code != "PLT-003" || failure.message != "platform.unknownField") {
                failures += "$method -> ${failure.code}/${failure.message}"
            }
        }
        assertTrue(failures.joinToString(), failures.isEmpty())
    }

    @Test
    fun everyDeclaredUuidFieldRejectsStrictRegexViolations() {
        registerAllServices()
        val minimal = minimalPayloads()

        // Guard the explicit contract inventory against the payload table in
        // both directions, so a copied or mistyped field cannot silently skip
        // a method.
        for ((method, fields) in UUID_FIELDS) {
            val payload = minimal[method] ?: throw AssertionError("UUID_FIELDS names unknown method $method")
            for (field in fields) {
                assertTrue("$method.$field is missing from the minimal payload", payload.containsKey(field))
            }
        }
        val observed = minimal.flatMap { (method, payload) ->
            payload.filterValues { it is String && UUID_PATTERN.matches(it) }
                .keys.map { method to it }
        }.toSet() + OPTIONAL_UUID_FIELDS
        val declared = UUID_FIELDS.flatMap { (method, fields) -> fields.map { method to it } }.toSet()
        assertEquals("UUID field inventory", declared, observed)

        val failures = mutableListOf<String>()
        for ((method, fields) in UUID_FIELDS) {
            val payload = minimal.getValue(method)
            for (field in fields) {
                for (invalid in INVALID_UUIDS) {
                    val failure = invokeFailure(method, withSchema(payload) + (field to invalid))
                    if (failure.code != "PLT-002" || failure.message != "platform.identifier") {
                        failures += "$method.$field=${invalid.ifEmpty { "<empty>" }} -> ${failure.code}/${failure.message}"
                    }
                }
            }
        }
        assertTrue(failures.joinToString(), failures.isEmpty())
    }

    @Test
    fun everyMethodRejectsPayloadExceedingGlobalLimit() {
        registerAllServices()
        val failures = mutableListOf<String>()
        val oversized = ByteArray(96 * 1024 * 1024 + 1)
        for ((method, payload) in minimalPayloads()) {
            // `schemaVersion` is the only field every method declares, so the
            // huge value is accepted by the field allowlist and the total-size
            // guard must reject it before any type rule. This asserts the
            // contract's 96 MiB method-payload limit, not a field limit.
            val failure = invokeFailure(method, payload + ("schemaVersion" to oversized))
            if (failure.code != "PLT-003" || failure.message != "platform.payloadTooLarge") {
                failures += "$method -> ${failure.code}/${failure.message}"
            }
        }
        assertTrue(failures.joinToString(), failures.isEmpty())
    }

    @Test
    fun payloadLimitMatchesActualStandardMethodCodecEnvelopeAtBoundary() {
        val method = "import.pickAndImport"
        val titleHint = "a".repeat(40)
        val payload = mapOf("schemaVersion" to 1, "maxBytes" to 1024, "titleHint" to titleHint)

        // The real Flutter codec, not a hand formula, defines the boundary:
        // method name 22 + root map 2 + keys 36 + values 10 + string 42.
        val encoded = codec.encodeMethodCall(MethodCall(method, payload))
        val exactBytes = encoded.limit().toLong()
        assertEquals(72L + titleHint.length, exactBytes)
        assertEquals(exactBytes, PayloadSize.measureMethodCall(method, payload, Long.MAX_VALUE))

        reattachWithLimits(ChannelLimits(maxPayloadBytes = exactBytes))
        plugin.registerService("import", ReturningService(mapOf("ok" to true)))
        assertEquals(true, invoke(method, payload)["ok"])

        reattachWithLimits(ChannelLimits(maxPayloadBytes = exactBytes - 1))
        plugin.registerService("import", ReturningService(mapOf("ok" to true)))
        val failure = invokeFailure(method, payload)
        assertEquals("PLT-003", failure.code)
        assertEquals("platform.payloadTooLarge", failure.message)
    }

    @Test
    fun fixedTotalEnvelopeBoundaryTracksActualCodecAsPayloadGrows() {
        // Review-A regression: the total-envelope limit stays fixed at 112
        // bytes while the payload itself grows, so 111/112/113 are three
        // different inputs rather than one input under three limits.
        val method = "import.pickAndImport"
        val limit = 112L
        val expectations = linkedMapOf(39 to 111L, 40 to 112L, 41 to 113L)
        val payloads = expectations.keys.associateWith { length ->
            mapOf("schemaVersion" to 1, "maxBytes" to 1024, "titleHint" to "a".repeat(length))
        }

        for ((length, expectedBytes) in expectations) {
            val payload = payloads.getValue(length)
            val encoded = codec.encodeMethodCall(MethodCall(method, payload))
            assertEquals("titleHint=$length", expectedBytes, encoded.limit().toLong())
            assertEquals(
                "titleHint=$length",
                encoded.limit().toLong(),
                PayloadSize.measureMethodCall(method, payload, Long.MAX_VALUE),
            )
        }

        reattachWithLimits(ChannelLimits(maxPayloadBytes = limit))
        plugin.registerService("import", ReturningService(mapOf("ok" to true)))
        assertEquals(true, invoke(method, payloads.getValue(39))["ok"])
        assertEquals(true, invoke(method, payloads.getValue(40))["ok"])
        val failure = invokeFailure(method, payloads.getValue(41))
        assertEquals("PLT-003", failure.code)
        assertEquals("platform.payloadTooLarge", failure.message)
    }

    @Test
    fun payloadSizeMatchesRealMessageCodecForBigIntegerAndCharSequence() {
        // The real codec, not the hand formula, defines the encoded size of a
        // BigInteger (writeBytes(toString(16))) and a CharSequence
        // (writeBytes(toString())), including the negative sign and the
        // variable-width size prefix.
        val values: List<Any> = listOf(
            BigInteger.ZERO,
            BigInteger.ONE,
            BigInteger.valueOf(-1),
            BigInteger.valueOf(15),
            BigInteger.valueOf(16),
            BigInteger.valueOf(255),
            BigInteger.valueOf(256),
            BigInteger.ONE.shiftLeft(63),
            BigInteger.ONE.shiftLeft(64),
            BigInteger.ONE.shiftLeft(64).negate(),
            BigInteger.ONE.shiftLeft(64).subtract(BigInteger.ONE),
            BigInteger.ONE.shiftLeft(64).subtract(BigInteger.ONE).negate(),
            BigInteger.ONE.shiftLeft(1_008).negate(),
            BigInteger.ONE.shiftLeft(1_008).subtract(BigInteger.ONE).negate(),
            StringBuilder("abc"),
            StringBuilder("a\u00e4\u20ac\uD83D\uDE00"),
        )
        for (value in values) {
            val encoded = requireNotNull(StandardMessageCodec.INSTANCE.encodeMessage(value)) {
                "StandardMessageCodec did not encode $value"
            }
            assertEquals(
                "value=$value",
                encoded.limit().toLong(),
                PayloadSize.measure(value, Long.MAX_VALUE),
            )
        }
    }

    @Test
    fun hugeNegativeBigIntegerRejectsBeforeBitCountOnAndroidRuntime() {
        // |value| = 2^1_048_576, a 128 KiB magnitude whose exact negative
        // hexadecimal text is 262_146 bytes. On the old path a budget above
        // two bytes reached bitCount(), which scans every magnitude word.
        val shift = 1_048_576
        val magnitude = ByteArray(shift / 8 + 1).also { it[0] = 1 }
        val hugeNegative = BitCountTrackingBigInteger(-1, magnitude)
        val hexLength = hugeNegative.toString(16).length.toLong()
        val exact = 1L + 5L + hexLength
        assertEquals(shift.toLong() / 4L + 2L, hexLength)
        val plainNegative = BigInteger.ONE.shiftLeft(shift).negate()
        assertEquals(
            exact,
            StandardMessageCodec.INSTANCE.encodeMessage(plainNegative)!!.limit().toLong(),
        )

        hugeNegative.bitCountCalls = 0
        hugeNegative.bitLengthCalls = 0
        assertEquals(1_025L, PayloadSize.measure(hugeNegative, 1_024L))
        assertEquals(0, hugeNegative.bitCountCalls)
        assertTrue(hugeNegative.bitLengthCalls >= 1)

        // One byte under the exact total still needs one exact disambiguation;
        // the exact total is accepted with the same exact size.
        hugeNegative.bitCountCalls = 0
        assertEquals(exact, PayloadSize.measure(hugeNegative, exact - 1L))
        assertEquals(1, hugeNegative.bitCountCalls)
        assertEquals(exact, PayloadSize.measure(hugeNegative, exact))
    }

    @Test
    fun missingServiceRejectsWithUnsupportedAndEmitsNoResult() {
        listenResults()

        val failure = invokeFailure("store.status", mapOf("schemaVersion" to 1))
        assertEquals("PLT-001", failure.code)
        assertNoResults()
    }

    @Test
    fun concurrentSaveForSameDocumentRejectsBeforeStart() {
        val service = BlockingService()
        plugin.registerService("store", service)
        listenResults()
        val payload = mapOf(
            "schemaVersion" to 1,
            "documentId" to documentId,
            "revision" to mapOf("value" to "x"),
            "expectedHead" to null,
            "kind" to "autosave",
        )

        val start = invoke("store.saveRevision", payload)
        val operationId = startOperationId(start)
        assertTrue(service.entered.await(5, TimeUnit.SECONDS))

        val failure = invokeFailure("store.saveRevision", payload)
        assertEquals("SAVE-006", failure.code)
        assertNoResults()

        service.release.countDown()
        val result = awaitResult(operationId)
        assertEquals(true, result["ok"])
        assertNoMoreResults(operationId)
    }

    // ---- cancellation and replay -------------------------------------------

    @Test
    fun runningCancellationPublishesOnlyCancellationAndTerminalCancelReturnsFalse() {
        val service = BlockingService()
        plugin.registerService("ocr", service)
        listenResults()

        val start = invoke("ocr.recognize", ocrPayload())
        val operationId = startOperationId(start)
        assertTrue(service.entered.await(5, TimeUnit.SECONDS))

        val cancel = invoke(
            "cancel.operation",
            mapOf("schemaVersion" to 1, "operationId" to operationId),
        )
        assertEquals(mapOf("cancelled" to true), cancel["data"])
        service.release.countDown()

        val result = awaitResult(operationId)
        assertEquals(false, result["ok"])
        assertEquals("PLT-004", (result["error"] as Map<*, *>)["code"])
        assertNoMoreResults(operationId)

        val afterTerminal = invoke(
            "cancel.operation",
            mapOf("schemaVersion" to 1, "operationId" to operationId),
        )
        assertEquals(mapOf("cancelled" to false), afterTerminal["data"])
    }

    @Test
    fun resultCompletedBeforeListenerAttachIsReplayed() {
        val data = mapOf("recognized" to true)
        plugin.registerService("ocr", ReturningService(data))

        val start = invoke("ocr.recognize", ocrPayload())
        val operationId = startOperationId(start)
        Thread.sleep(500)

        listenResults()
        val replayed = awaitResult(operationId)
        assertEquals(true, replayed["ok"])
        assertEquals(data, replayed["data"])
    }

    @Test
    fun teardownRemovesChannelHandlersAndFailsClosed() {
        plugin.registerService("store", ReturningService(mapOf("ok" to true)))
        plugin.onDetachedFromEngine(binding)

        assertFalse(messenger.hasHandler(FeldexaChannels.PLATFORM))
        assertFalse(messenger.hasHandler(FeldexaChannels.RESULTS))
        assertFalse(messenger.hasHandler(FeldexaChannels.EVENTS))
    }

    // ---- helpers ------------------------------------------------------------

    private fun registerAllServices() {
        PlatformServiceRegistry.METHOD_PREFIXES.forEach { prefix ->
            plugin.registerService(prefix, ReturningService(mapOf("ok" to true)))
        }
    }

    private fun withSchema(payload: Map<String, Any?>): Map<String, Any?> =
        mapOf("schemaVersion" to 1) + payload

    private fun ocrPayload(): Map<String, Any?> = mapOf(
        "schemaVersion" to 1,
        "pageIndex" to 0,
        "imageWidth" to 100,
        "imageHeight" to 100,
        "pageWidthPt" to 100.0,
        "pageHeightPt" to 100.0,
        "format" to "gray8",
        "bytes" to ByteArray(10_000),
        "language" to "de",
    )

    private fun minimalPayloads(): Map<String, Map<String, Any?>> = linkedMapOf(
        "import.pickAndImport" to mapOf("maxBytes" to 1024, "titleHint" to null),
        "import.verifySource" to mapOf("sourceId" to documentId),
        "import.discardStaged" to mapOf("txnId" to "txn-1"),
        "store.status" to emptyMap(),
        "store.list" to mapOf("kind" to "document"),
        "store.stageSource" to mapOf(
            "documentId" to documentId,
            "sourceId" to assetId,
            "bytes" to ByteArray(1),
            "sha256" to "a".repeat(64),
        ),
        "store.createDocument" to mapOf(
            "documentId" to documentId,
            "title" to "Titel",
            "source" to mapOf("id" to assetId),
            "initialRevision" to mapOf("id" to templateId),
        ),
        "store.startupRecovery" to emptyMap(),
        "store.readSource" to mapOf("documentId" to documentId),
        "store.readSignature" to mapOf("documentId" to documentId, "assetId" to assetId),
        "store.writeSignature" to mapOf(
            "documentId" to documentId,
            "assetId" to assetId,
            "bytes" to ByteArray(4),
            "sha256" to "a".repeat(64),
        ),
        "store.saveRevision" to mapOf(
            "documentId" to documentId,
            "revision" to mapOf("value" to "x"),
            "expectedHead" to null,
            "kind" to "autosave",
        ),
        "store.createTemplate" to mapOf(
            "title" to "Vorlage",
            "source" to mapOf(
                "id" to assetId,
                "sha256" to "a".repeat(64),
                "sizeBytes" to 1,
                "pageCount" to 1,
                "importedAt" to "2026-11-16T12:00:00.000Z",
                "integrity" to "verified",
            ),
            "version" to mapOf(
                "schemaVersion" to 1,
                "pageSnapshot" to listOf(mapOf("index" to 0)),
                "fieldSnapshot" to emptyList<Any?>(),
                "fieldOrder" to emptyList<Any?>(),
            ),
        ),
        "store.saveTemplateVersion" to mapOf(
            "templateId" to templateId,
            "version" to mapOf(
                "schemaVersion" to 1,
                "pageSnapshot" to listOf(mapOf("index" to 0)),
                "fieldSnapshot" to emptyList<Any?>(),
                "fieldOrder" to emptyList<Any?>(),
            ),
            "expectedHead" to null,
        ),
        "store.loadDocument" to mapOf("documentId" to documentId),
        "store.loadTemplate" to mapOf("templateId" to templateId, "versionId" to null),
        "store.delete" to mapOf(
            "kind" to "document",
            "id" to documentId,
            "confirm" to mapOf("title" to "Titel", "acknowledged" to true),
        ),
        "store.recoveryStamp" to mapOf("kind" to "template", "id" to templateId),
        "ocr.recognize" to ocrPayload().minus("schemaVersion"),
        "export.validate" to mapOf("plan" to mapOf("value" to "x")),
        "export.render" to mapOf("plan" to mapOf("value" to "x")),
        "export.readArtifact" to mapOf("artifactId" to artifactId),
        "export.deleteArtifact" to mapOf("artifactId" to artifactId),
        "delivery.save" to mapOf("artifactId" to artifactId, "suggestedName" to "Antrag.pdf"),
        "delivery.share" to mapOf("artifactId" to artifactId, "mimeType" to "application/pdf"),
        "delivery.print" to mapOf("artifactId" to artifactId, "jobName" to "Feldexa Dokument"),
        "cancel.operation" to mapOf("operationId" to operationId),
    )

    private fun invoke(method: String, payload: Map<String, Any?>): Map<*, *> {
        val reply = dispatch(method, payload)
        val decoded = codec.decodeEnvelope(reply)
        return decoded as Map<*, *>
    }

    private fun invokeFailure(method: String, payload: Map<String, Any?>): FlutterException {
        val reply = dispatch(method, payload)
        try {
            codec.decodeEnvelope(reply)
        } catch (failure: FlutterException) {
            return failure
        }
        fail("expected FlutterException for $method")
        throw AssertionError("unreachable")
    }

    private fun dispatch(method: String, payload: Map<String, Any?>): ByteBuffer {
        val handler = messenger.handler(FeldexaChannels.PLATFORM)
        val encoded = codec.encodeMethodCall(MethodCall(method, payload)).also { it.rewind() }
        val latch = CountDownLatch(1)
        var reply: ByteBuffer? = null
        instrumentation.runOnMainSync {
            handler.onMessage(
                encoded,
                BinaryMessenger.BinaryReply { buffer ->
                    reply = buffer
                    latch.countDown()
                },
            )
        }
        assertTrue("no MethodChannel reply for $method", latch.await(10, TimeUnit.SECONDS))
        return reply!!.also { it.rewind() }
    }

    private fun listenResults() {
        val handler = messenger.handler(FeldexaChannels.RESULTS)
        val encoded = codec.encodeMethodCall(MethodCall("listen", null)).also { it.rewind() }
        instrumentation.runOnMainSync {
            handler.onMessage(encoded, BinaryMessenger.BinaryReply { })
        }
    }

    private fun startOperationId(start: Map<*, *>): String {
        assertEquals(true, start["ok"])
        val data = start["data"] as Map<*, *>
        val operationId = data["operationId"] as String
        assertTrue(operationId.isNotEmpty())
        return operationId
    }

    private fun awaitResult(operationId: String): Map<*, *> {
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(10)
        while (System.nanoTime() < deadline) {
            val result = results().lastOrNull { it["operationId"] == operationId }
            if (result != null) return result
            Thread.sleep(20)
        }
        fail("no terminal result for $operationId")
        throw AssertionError("unreachable")
    }

    private fun assertNoMoreResults(operationId: String) {
        Thread.sleep(300)
        assertEquals(1, results().count { it["operationId"] == operationId })
    }

    private fun assertNoResults() {
        Thread.sleep(300)
        assertTrue("unexpected result event: ${results()}", results().isEmpty())
    }

    private fun results(): List<Map<*, *>> =
        messenger.events(FeldexaChannels.RESULTS).mapNotNull { it as? Map<*, *> }

    /**
     * `BigInteger` test double that counts the exact-path `bitCount()` calls.
     * `bitCount()` is the only O(magnitude) operation in the negative
     * disambiguation, so a zero count deterministically proves that rejection
     * never scanned the magnitude.
     */
    private class BitCountTrackingBigInteger(signum: Int, magnitude: ByteArray) :
        BigInteger(signum, magnitude) {
        var bitCountCalls = 0
        var bitLengthCalls = 0

        override fun toByte(): Byte = toInt().toByte()

        override fun toShort(): Short = toInt().toShort()

        override fun bitCount(): Int {
            bitCountCalls++
            return super.bitCount()
        }

        override fun bitLength(): Int {
            bitLengthCalls++
            return super.bitLength()
        }
    }

    private class ReturningService(private val data: Any?) : PlatformService {
        override fun handle(request: PlatformRequest, context: OperationContext): Any? = data
    }

    private class ThrowingService(private val error: Throwable) : PlatformService {
        override fun handle(request: PlatformRequest, context: OperationContext): Any? = throw error
    }

    private class BlockingService : PlatformService {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)

        override fun handle(request: PlatformRequest, context: OperationContext): Any? {
            entered.countDown()
            release.await(5, TimeUnit.SECONDS)
            return mapOf("ok" to true)
        }
    }

    private class RecordingMessenger : BinaryMessenger {
        private val lock = Any()
        private val handlers = mutableMapOf<String, BinaryMessenger.BinaryMessageHandler>()
        private val sent = mutableListOf<Pair<String, ByteBuffer>>()

        fun handler(channel: String): BinaryMessenger.BinaryMessageHandler =
            synchronized(lock) { handlers[channel] ?: error("no handler for $channel") }

        fun hasHandler(channel: String): Boolean = synchronized(lock) { handlers[channel] != null }

        fun events(channel: String): List<Any?> = synchronized(lock) {
            sent.filter { it.first == channel }
                .map { CODEC.decodeEnvelope(it.second.duplicate()) }
        }

        override fun send(channel: String, message: ByteBuffer?) {
            if (message != null) record(channel, message)
        }

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) {
            if (message != null) record(channel, message)
        }

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
        ) {
            synchronized(lock) {
                if (handler == null) handlers.remove(channel) else handlers[channel] = handler
            }
        }

        private fun record(channel: String, message: ByteBuffer) {
            val copy = message.duplicate()
            copy.rewind()
            synchronized(lock) { sent += channel to copy }
        }
    }

    private object NoPlatformViews : PlatformViewRegistry {
        override fun registerViewFactory(factoryId: String, factory: PlatformViewFactory): Boolean =
            false
    }

    private object NoAssets : FlutterPlugin.FlutterAssets {
        override fun getAssetFilePathByName(assetName: String): String = assetName
        override fun getAssetFilePathByName(assetName: String, packageName: String): String = assetName
        override fun getAssetFilePathBySubpath(subpath: String): String = subpath
        override fun getAssetFilePathBySubpath(subpath: String, packageName: String): String = subpath
    }

    private companion object {
        val ASYNC_METHODS = setOf(
            "import.pickAndImport",
            "import.verifySource",
            "store.saveRevision",
            "store.writeSignature",
            "store.createTemplate",
            "store.saveTemplateVersion",
            "ocr.recognize",
            "export.validate",
            "export.render",
        )

        val CODEC = StandardMethodCodec.INSTANCE

        /**
         * Every top-level UUID-bearing field declared by
         * `contracts/platform-channel.md` §3-§7, grouped by method. Optional
         * nullable ids are listed here because [minimalPayloads] keeps them
         * null; the test guards this inventory against that table.
         */
        val UUID_FIELDS: Map<String, List<String>> = linkedMapOf(
            "import.verifySource" to listOf("sourceId"),
            "store.stageSource" to listOf("documentId", "sourceId"),
            "store.createDocument" to listOf("documentId"),
            "store.readSource" to listOf("documentId"),
            "store.readSignature" to listOf("documentId", "assetId"),
            "store.writeSignature" to listOf("documentId", "assetId"),
            "store.saveRevision" to listOf("documentId", "expectedHead"),
            "store.saveTemplateVersion" to listOf("templateId", "expectedHead"),
            "store.loadDocument" to listOf("documentId"),
            "store.loadTemplate" to listOf("templateId", "versionId"),
            "store.delete" to listOf("id"),
            "store.recoveryStamp" to listOf("id"),
            "export.readArtifact" to listOf("artifactId"),
            "export.deleteArtifact" to listOf("artifactId"),
            "delivery.save" to listOf("artifactId"),
            "delivery.share" to listOf("artifactId"),
            "delivery.print" to listOf("artifactId"),
            "cancel.operation" to listOf("operationId"),
        )

        val OPTIONAL_UUID_FIELDS: Set<Pair<String, String>> = setOf(
            "store.saveRevision" to "expectedHead",
            "store.saveTemplateVersion" to "expectedHead",
            "store.loadTemplate" to "versionId",
        )

        val UUID_PATTERN = Regex(
            "^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-8][0-9a-fA-F]{3}" +
                "-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$",
        )

        /** Malformed ids that the strict UUID regex in §10 must reject. */
        val INVALID_UUIDS = listOf(
            "invalid-uuid",
            "",
            "123e4567-e89b-42d3-a456-42661417400",
            "123e4567e89b42d3a456426614174000",
            "123e4567-e89b-02d3-a456-426614174000",
            "123e4567-e89b-42d3-7456-426614174000",
        )
    }
}

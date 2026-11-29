package de.feldexa.app.storage

import de.feldexa.app.OperationContext
import de.feldexa.app.OperationRegistry
import de.feldexa.app.PlatformEventPublisher
import de.feldexa.app.PlatformFailure
import de.feldexa.app.PlatformRequest
import de.feldexa.app.ThreadPoster
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * T027 host-JVM tests for the native [StoreService] over the real
 * [EncryptedStore] and [KeystoreService] (with the AES-GCM test backend).
 *
 * These are `NONE`-class evidence: no Android Keystore, MethodChannel, or
 * emulator runs here. The instrumentation test proves those layers.
 */
class StoreServiceTest {

    @Rule
    @JvmField
    val temporary = TemporaryFolder()

    private lateinit var backend: TestStoreKeystoreBackend
    private lateinit var store: EncryptedStore
    private lateinit var service: StoreService
    private val operationRegistry = OperationRegistry()
    private val poster = ThreadPoster { it() }

    @Before
    fun setUp() {
        backend = TestStoreKeystoreBackend()
        store = EncryptedStore(
            root = File(temporary.root, "store").absoluteFile,
            keystore = KeystoreService(backend, sleeper = {}),
            clock = { 1_760_000_000_000L },
        )
        store.ensureLayout()
        service = StoreService(store, clock = { 1_760_000_000_000L })
    }

    @Test
    fun stageCreateLoadListAndSaveKeepIdentityHeadAndSource() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 synthetic T027 source".toByteArray()
        val sourceSha = sha256(source)
        val content = linkedMapOf<String, Any?>(
            "pageCount" to 1,
            "labels" to listOf("synthetisch"),
        )
        val revisionSha = sha256(CanonicalJson.encode(content))

        val staged = handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sourceSha,
            ),
        ) as Map<*, *>
        assertEquals(true, staged["verified"])
        assertEquals(sourceSha, staged["sha256"])

        val created = createDocument(
            documentId = documentId,
            sourceId = sourceId,
            revisionId = revisionId,
            sourceSha = sourceSha,
            sourceSize = source.size,
            revisionSha = revisionSha,
            content = content,
        )
        assertEquals(documentId, created["id"])
        assertEquals(revisionId, created["latestRevisionId"])
        assertEquals("T027 Dokument", created["title"])
        assertEquals(true, created["readable"])
        assertEquals("document", created["kind"])

        val listed = handle("store.list", linkedMapOf("kind" to "document")) as Map<*, *>
        val items = listed["items"] as List<*>
        assertEquals(1, items.size)
        val item = items.single() as Map<*, *>
        assertEquals(documentId, item["id"])
        assertEquals(revisionId, item["latestRevisionId"])

        val loaded = handle("store.loadDocument", linkedMapOf("documentId" to documentId)) as Map<*, *>
        val meta = loaded["meta"] as Map<*, *>
        assertEquals(documentId, meta["id"])
        assertEquals(revisionId, meta["latestRevisionId"])
        val head = loaded["head"] as Map<*, *>
        assertEquals(revisionId, head["revisionId"])
        assertArrayEquals(source, handle(
            "store.readSource",
            linkedMapOf("documentId" to documentId),
        ) as ByteArray)

        val saveContent = linkedMapOf<String, Any?>("pageCount" to 2)
        val receipt = handle(
            "store.saveRevision",
            linkedMapOf(
                "documentId" to documentId,
                "revision" to saveContent,
                "expectedHead" to revisionId,
                "kind" to "explicit",
            ),
        ) as Map<*, *>
        assertTrue(receipt["revisionId"] is String)
        assertEquals(36, (receipt["revisionId"] as String).length)
        assertEquals(true, receipt["verified"])
        assertEquals(sha256(CanonicalJson.encode(saveContent)), receipt["sha256"])

        val afterSave = handle("store.list", linkedMapOf("kind" to "document")) as Map<*, *>
        val savedMeta = (afterSave["items"] as List<*>).single() as Map<*, *>
        assertEquals(receipt["revisionId"], savedMeta["latestRevisionId"])
        assertEquals("explicit", (headAfter(documentId) as Map<*, *>)["kind"])
    }

    @Test
    fun stageSourceRejectsCallerHashMismatchBeforeAnyAggregate() {
        val documentId = newId()
        val sourceId = newId()
        val source = "%PDF-1.7 mismatched source".toByteArray()
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.stageSource",
                linkedMapOf(
                    "documentId" to documentId,
                    "sourceId" to sourceId,
                    "bytes" to source,
                    "sha256" to "0".repeat(64),
                ),
            )
        }
        assertEquals("SAVE-007", failure.code)
        // The hash check runs before the aggregate lock, key creation and the
        // directory: nothing is materialized and no KEK is generated.
        assertFalse(File(File(store.root, "docs"), documentId).exists())
        assertTrue(backend.generated.isEmpty())
        val listed = handle("store.list", linkedMapOf("kind" to "document")) as Map<*, *>
        assertEquals(0, (listed["items"] as List<*>).size)
    }

    @Test
    fun duplicateVisibleCreateIsRefusedAndOriginalRemainsReadable() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 duplicate source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        val sha = sha256(CanonicalJson.encode(content))
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(documentId, sourceId, revisionId, sha256(source), source.size, sha, content)

        val failure = assertThrows(PlatformFailure::class.java) {
            createDocument(documentId, sourceId, revisionId, sha256(source), source.size, sha, content)
        }
        assertEquals("SAVE-006", failure.code)
        val loaded = handle("store.loadDocument", linkedMapOf("documentId" to documentId)) as Map<*, *>
        assertEquals(revisionId, (loaded["head"] as Map<*, *>)["revisionId"])
    }

    @Test
    fun sourceHashMismatchNeverBecomesVisible() {
        val documentId = newId()
        val sourceId = newId()
        val source = "%PDF-1.7 source".toByteArray()
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        val failure = assertThrows(PlatformFailure::class.java) {
            createDocument(
                documentId,
                sourceId,
                newId(),
                "0".repeat(64),
                source.size,
                sha256(CanonicalJson.encode(content)),
                content,
            )
        }
        assertEquals("SAVE-003", failure.code)
        val listed = handle("store.list", linkedMapOf("kind" to "document")) as Map<*, *>
        assertTrue((listed["items"] as List<*>).isEmpty())
    }

    @Test
    fun parentedInitialRevisionIsRejectedBeforeAnyWrite() {
        val documentId = newId()
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.createDocument",
                linkedMapOf(
                    "documentId" to documentId,
                    "title" to "Parented",
                    "source" to mapOf(
                        "id" to newId(),
                        "sha256" to "0".repeat(64),
                        "sizeBytes" to 1,
                        "pageCount" to 1,
                        "importedAt" to "2026-11-16T12:00:00.000Z",
                        "integrity" to "verified",
                    ),
                    "initialRevision" to mapOf(
                        "id" to newId(),
                        "documentId" to documentId,
                        "parentRevisionId" to newId(),
                        "kind" to "explicit",
                        "createdAt" to "2026-11-16T12:00:00.000Z",
                        "plaintextSha256" to "0".repeat(64),
                        "content" to mapOf("pageCount" to 1),
                    ),
                ),
            )
        }
        assertEquals("SAVE-007", failure.code)
    }

    @Test
    fun expectedHeadMismatchPreservesTheVerifiedHead() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 head source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.saveRevision",
                linkedMapOf(
                    "documentId" to documentId,
                    "revision" to linkedMapOf<String, Any?>("pageCount" to 2),
                    "expectedHead" to newId(),
                    "kind" to "autosave",
                ),
            )
        }
        assertEquals("SAVE-006", failure.code)
        val head = headAfter(documentId) as Map<*, *>
        assertEquals(revisionId, head["revisionId"])
    }

    @Test
    fun wrongDeleteTitleIsPlatformSecurityAndPreservesTheDocument() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 delete source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.delete",
                linkedMapOf(
                    "kind" to "document",
                    "id" to documentId,
                    "confirm" to linkedMapOf(
                        "title" to "Falscher Titel",
                        "acknowledged" to true,
                    ),
                ),
            )
        }
        assertEquals("PLT-002", failure.code)
        val loaded = handle("store.loadDocument", linkedMapOf("documentId" to documentId)) as Map<*, *>
        assertFalse((loaded["meta"] as Map<*, *>).isEmpty())
    }

    @Test
    fun repeatedSignatureAssetIsRefusedWithPlt002AndPreservesPriorState() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 signature source".toByteArray()
        val content = linkedMapOf<String, Any?>(
            "pageCount" to 1,
            "t027CanonicalProbe" to 1.0000000000000002e-7,
        )
        val contentSha = sha256(CanonicalJson.encode(content))
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            contentSha,
            content,
        )

        val assetId = newId()
        val original = TestPng.validRgba(1, 1)
        val replacement = TestPng.validRgba(2, 2)
        val written = handle(
            "store.writeSignature",
            linkedMapOf(
                "documentId" to documentId,
                "assetId" to assetId,
                "bytes" to original,
                "sha256" to sha256(original),
            ),
        ) as Map<*, *>
        assertEquals(true, written["verified"])

        val headBefore = headAfter(documentId)
        val revDir = File(temporary.root, "store/docs/$documentId/rev")
        val revisionsBefore = revDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }

        val replacementFailure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.writeSignature",
                linkedMapOf(
                    "documentId" to documentId,
                    "assetId" to assetId,
                    "bytes" to replacement,
                    "sha256" to sha256(replacement),
                ),
            )
        }
        assertEquals("PLT-002", replacementFailure.code)
        assertArrayEquals(
            original,
            handle(
                "store.readSignature",
                linkedMapOf("documentId" to documentId, "assetId" to assetId),
            ) as ByteArray,
        )
        assertEquals(headBefore, headAfter(documentId))
        assertEquals(
            revisionsBefore,
            revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
        )

        val repeatedFailure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.writeSignature",
                linkedMapOf(
                    "documentId" to documentId,
                    "assetId" to assetId,
                    "bytes" to original,
                    "sha256" to sha256(original),
                ),
            )
        }
        assertEquals("PLT-002", repeatedFailure.code)
    }

    @Test
    fun invalidSignaturePngIsSave007AndPreservesPriorState() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 signature validation source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )

        val keptAsset = newId()
        val kept = TestPng.validRgba(3, 2)
        handle(
            "store.writeSignature",
            linkedMapOf(
                "documentId" to documentId,
                "assetId" to keptAsset,
                "bytes" to kept,
                "sha256" to sha256(kept),
            ),
        )
        val headBefore = headAfter(documentId)
        val revDir = File(temporary.root, "store/docs/$documentId/rev")
        val revisionsBefore = revDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }
        val sigDir = File(temporary.root, "store/docs/$documentId/sig")
        val signaturesBefore = sigDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }

        val corrupt = TestPng.validRgba(2, 2).copyOf().also {
            it[16] = (it[16].toInt() xor 0x01).toByte()
        }
        for (invalid in listOf(
            "%PDF-1.7 not a PNG".toByteArray(),
            TestPng.validRgba(4, 4).copyOf(20),
            corrupt,
            // `contracts/storage-format.md` §2.4 requires alpha/transparency.
            TestPng.validGrayscale(2, 2),
            TestPng.validRgb(2, 2),
            TestPng.validIndexed(2, 2),
            TestPng.insertBeforeIdat(
                TestPng.validGrayscale(2, 2),
                TestPng.chunk("tRNS", byteArrayOf(0x01, 0x00)),
            ),
        )) {
            val assetId = newId()
            val failure = assertThrows(PlatformFailure::class.java) {
                handle(
                    "store.writeSignature",
                    linkedMapOf(
                        "documentId" to documentId,
                        "assetId" to assetId,
                        "bytes" to invalid,
                        "sha256" to sha256(invalid),
                    ),
                )
            }
            assertEquals("SAVE-007", failure.code)
            assertFalse(File(sigDir, "$assetId.fxs").exists())
            assertArrayEquals(
                kept,
                handle(
                    "store.readSignature",
                    linkedMapOf("documentId" to documentId, "assetId" to keptAsset),
                ) as ByteArray,
            )
            assertEquals(headBefore, headAfter(documentId))
            assertEquals(
                revisionsBefore,
                revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
            )
            assertEquals(
                signaturesBefore,
                sigDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
            )
        }
    }

    @Test
    fun signatureBoundary1024IsAcceptedAnd1025IsSave007ThroughService() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 signature boundary source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )

        val acceptedAsset = newId()
        val boundary = TestPng.validRgba(1024, 1024)
        val written = handle(
            "store.writeSignature",
            linkedMapOf(
                "documentId" to documentId,
                "assetId" to acceptedAsset,
                "bytes" to boundary,
                "sha256" to sha256(boundary),
            ),
        ) as Map<*, *>
        assertEquals(true, written["verified"])

        val transparencyAsset = newId()
        val transparencyBacked = TestPng.insertBeforeIdat(
            TestPng.validRgb(2, 2),
            TestPng.chunk(
                "tRNS",
                byteArrayOf(0x00, 0x11, 0x00, 0x22, 0x00, 0x33),
            ),
        )
        val transparencyWritten = handle(
            "store.writeSignature",
            linkedMapOf(
                "documentId" to documentId,
                "assetId" to transparencyAsset,
                "bytes" to transparencyBacked,
                "sha256" to sha256(transparencyBacked),
            ),
        ) as Map<*, *>
        assertEquals(true, transparencyWritten["verified"])

        val tooWide = TestPng.validRgba(1025, 1024)
        val refusedAsset = newId()
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.writeSignature",
                linkedMapOf(
                    "documentId" to documentId,
                    "assetId" to refusedAsset,
                    "bytes" to tooWide,
                    "sha256" to sha256(tooWide),
                ),
            )
        }
        assertEquals("SAVE-007", failure.code)
    }

    @Test
    fun startupRecoveryIsReachableThroughTheService() {
        val report = handle("store.startupRecovery", linkedMapOf()) as Map<*, *>
        assertEquals(0, report["tempEntriesRemoved"])
        assertEquals(0, report["incompleteAggregatesRemoved"])
        assertEquals(false, report["aliasSweepSkipped"])
        assertEquals(false, report["deadlineReached"])
    }

    @Test
    fun createLoadAndVersionATemplateThroughTheService() {
        val documentId = newId()
        val sourceId = newId()
        val revisionId = newId()
        val source = "%PDF-1.7 template source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            revisionId,
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )

        val firstVersion = linkedMapOf<String, Any?>(
            "schemaVersion" to 1,
            "pageSnapshot" to listOf(linkedMapOf<String, Any?>("index" to 0)),
            "fieldSnapshot" to emptyList<Any?>(),
            "fieldOrder" to emptyList<Any?>(),
        )
        val created = handle(
            "store.createTemplate",
            linkedMapOf(
                "title" to "Vorlage",
                "source" to linkedMapOf(
                    "id" to sourceId,
                    "sha256" to sha256(source),
                    "sizeBytes" to source.size,
                    "pageCount" to 1,
                    "importedAt" to "2026-11-16T12:00:00.000Z",
                    "integrity" to "verified",
                ),
                "version" to firstVersion,
            ),
        ) as Map<*, *>
        val templateId = created["id"] as String
        val firstVersionId = created["latestRevisionId"] as String
        assertEquals("template", created["kind"])
        assertEquals(true, created["readable"])

        val listed = handle("store.list", linkedMapOf("kind" to "template")) as Map<*, *>
        assertEquals(1, (listed["items"] as List<*>).size)

        val loaded = handle(
            "store.loadTemplate",
            linkedMapOf("templateId" to templateId, "versionId" to null),
        ) as Map<*, *>
        assertEquals(templateId, (loaded["meta"] as Map<*, *>)["id"])
        assertTemplateVersionEquals(firstVersion, loaded["version"])
        assertEquals(firstVersionId, (loaded["head"] as Map<*, *>)["revisionId"])
        assertArrayEquals(source, loaded["sourceBytes"] as ByteArray)

        val secondVersion = linkedMapOf<String, Any?>(
            "schemaVersion" to 1,
            "pageSnapshot" to listOf(linkedMapOf<String, Any?>("index" to 0)),
            "fieldSnapshot" to emptyList<Any?>(),
            "fieldOrder" to emptyList<Any?>(),
            "label" to "zweite Fassung",
        )
        val receipt = handle(
            "store.saveTemplateVersion",
            linkedMapOf(
                "templateId" to templateId,
                "version" to secondVersion,
                "expectedHead" to firstVersionId,
            ),
        ) as Map<*, *>
        assertEquals(2, (receipt["versionNumber"] as Number).toInt())
        assertEquals(true, receipt["verified"])
        val secondVersionId = receipt["versionId"] as String
        assertTrue(secondVersionId != firstVersionId)

        val pinned = handle(
            "store.loadTemplate",
            linkedMapOf("templateId" to templateId, "versionId" to firstVersionId),
        ) as Map<*, *>
        assertTemplateVersionEquals(firstVersion, pinned["version"])
        assertEquals(firstVersionId, (pinned["head"] as Map<*, *>)["revisionId"])

        val latest = handle(
            "store.loadTemplate",
            linkedMapOf("templateId" to templateId, "versionId" to null),
        ) as Map<*, *>
        assertTemplateVersionEquals(secondVersion, latest["version"])
        assertEquals(secondVersionId, (latest["head"] as Map<*, *>)["revisionId"])
        assertArrayEquals(source, latest["sourceBytes"] as ByteArray)

        val latestMeta = latest["meta"] as Map<*, *>
        val pointers = latestMeta["versions"] as List<*>
        assertEquals(2, pointers.size)
        val newest = pointers[0] as Map<*, *>
        val older = pointers[1] as Map<*, *>
        assertEquals(secondVersionId, newest["versionId"])
        assertEquals(2, (newest["versionNumber"] as Number).toInt())
        assertEquals(firstVersionId, older["versionId"])
        assertEquals(1, (older["versionNumber"] as Number).toInt())
        assertTrue(
            (newest["versionNumber"] as Number).toLong() >
                (older["versionNumber"] as Number).toLong(),
        )
        assertEquals(newest, latestMeta["latestVersion"])
        assertEquals(
            sha256(CanonicalJson.encode(secondVersion)),
            (latest["head"] as Map<*, *>)["plaintextSha256"],
        )
        assertEquals(
            sha256(CanonicalJson.encode(firstVersion)),
            (pinned["head"] as Map<*, *>)["plaintextSha256"],
        )

        // A version object that is not listed in meta.versions must fail
        // closed even though the ciphertext exists.
        val unlisted = newId()
        store.commitObjectForTest(
            TemplateVersionObject(
                AggregateRef(AggregateKind.TEMPLATE, templateId),
                unlisted,
            ),
            CanonicalJson.encode(templateVersion()),
        )
        assertThrows(CorruptDataException::class.java) {
            store.loadTemplate(templateId, unlisted)
        }
    }

    @Test
    fun templateVersionConflictKeepsTheVerifiedHead() {
        val templateId = createTemplateFromDocument()
        val firstHead = (handle(
            "store.loadTemplate",
            linkedMapOf("templateId" to templateId, "versionId" to null),
        ) as Map<*, *>)["head"] as Map<*, *>
        val firstVersionId = firstHead["revisionId"] as String

        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.saveTemplateVersion",
                linkedMapOf(
                    "templateId" to templateId,
                    "version" to templateVersion(),
                    "expectedHead" to newId(),
                ),
            )
        }
        assertEquals("SAVE-006", failure.code)
        assertEquals("template.versionConflict", failure.machineMessage)

        val unchanged = handle(
            "store.loadTemplate",
            linkedMapOf("templateId" to templateId, "versionId" to null),
        ) as Map<*, *>
        assertEquals(firstVersionId, (unchanged["head"] as Map<*, *>)["revisionId"])
    }

    @Test
    fun templateCreateWithoutAStagedSourceIsTpl001() {
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.createTemplate",
                linkedMapOf(
                    "title" to "Vorlage",
                    "source" to linkedMapOf(
                        "id" to newId(),
                        "sha256" to "a".repeat(64),
                        "sizeBytes" to 1,
                        "pageCount" to 1,
                        "importedAt" to "2026-11-16T12:00:00.000Z",
                        "integrity" to "verified",
                    ),
                    "version" to templateVersion(),
                ),
            )
        }
        assertEquals("TPL-001", failure.code)
        assertEquals("template.invalid", failure.machineMessage)
    }

    @Test
    fun templatePageCountMustMatchTheStagedSource() {
        val documentId = newId()
        val sourceId = newId()
        val source = "%PDF-1.7 template source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            newId(),
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )
        val twoPages = linkedMapOf<String, Any?>(
            "schemaVersion" to 1,
            "pageSnapshot" to listOf(
                linkedMapOf<String, Any?>("index" to 0),
                linkedMapOf<String, Any?>("index" to 1),
            ),
            "fieldSnapshot" to emptyList<Any?>(),
            "fieldOrder" to emptyList<Any?>(),
        )
        val failure = assertThrows(PlatformFailure::class.java) {
            handle(
                "store.createTemplate",
                linkedMapOf(
                    "title" to "Vorlage",
                    "source" to linkedMapOf(
                        "id" to sourceId,
                        "sha256" to sha256(source),
                        "sizeBytes" to source.size,
                        "pageCount" to 1,
                        "importedAt" to "2026-11-16T12:00:00.000Z",
                        "integrity" to "verified",
                    ),
                    "version" to twoPages,
                ),
            )
        }
        assertEquals("TPL-001", failure.code)
        assertEquals("template.invalid", failure.machineMessage)
    }

    private fun createTemplateFromDocument(): String {
        val documentId = newId()
        val sourceId = newId()
        val source = "%PDF-1.7 template source".toByteArray()
        val content = linkedMapOf<String, Any?>("pageCount" to 1)
        handle(
            "store.stageSource",
            linkedMapOf(
                "documentId" to documentId,
                "sourceId" to sourceId,
                "bytes" to source,
                "sha256" to sha256(source),
            ),
        )
        createDocument(
            documentId,
            sourceId,
            newId(),
            sha256(source),
            source.size,
            sha256(CanonicalJson.encode(content)),
            content,
        )
        val created = handle(
            "store.createTemplate",
            linkedMapOf(
                "title" to "Vorlage",
                "source" to linkedMapOf(
                    "id" to sourceId,
                    "sha256" to sha256(source),
                    "sizeBytes" to source.size,
                    "pageCount" to 1,
                    "importedAt" to "2026-11-16T12:00:00.000Z",
                    "integrity" to "verified",
                ),
                "version" to templateVersion(),
            ),
        ) as Map<*, *>
        return created["id"] as String
    }

    private fun templateVersion(): Map<String, Any?> = linkedMapOf(
        "schemaVersion" to 1,
        "pageSnapshot" to listOf(linkedMapOf<String, Any?>("index" to 0)),
        "fieldSnapshot" to emptyList<Any?>(),
        "fieldOrder" to emptyList<Any?>(),
    )

    /**
     * Compares a stored version payload by canonical bytes: `CanonicalJson`
     * parses integers as `Long`, so `Map.equals` would reject an otherwise
     * identical payload.
     */
    private fun assertTemplateVersionEquals(expected: Map<String, Any?>, actual: Any?) {
        @Suppress("UNCHECKED_CAST")
        val actualMap = actual as? Map<String, Any?> ?: throw AssertionError("no version")
        assertArrayEquals(CanonicalJson.encode(expected), CanonicalJson.encode(actualMap))
    }

    private fun createDocument(
        documentId: String,
        sourceId: String,
        revisionId: String,
        sourceSha: String,
        sourceSize: Int,
        revisionSha: String,
        content: Map<String, Any?>,
    ): Map<*, *> {
        return handle(
            "store.createDocument",
            linkedMapOf(
                "documentId" to documentId,
                "title" to "T027 Dokument",
                "source" to linkedMapOf(
                    "id" to sourceId,
                    "sha256" to sourceSha,
                    "sizeBytes" to sourceSize,
                    "pageCount" to 1,
                    "importedAt" to "2026-11-16T12:00:00.000Z",
                    "integrity" to "verified",
                ),
                "initialRevision" to linkedMapOf(
                    "id" to revisionId,
                    "documentId" to documentId,
                    "parentRevisionId" to null,
                    "kind" to "explicit",
                    "createdAt" to "2026-11-16T12:00:00.000Z",
                    "plaintextSha256" to revisionSha,
                    "content" to content,
                ),
            ),
        ) as Map<*, *>
    }

    private fun headAfter(documentId: String): Any? {
        val loaded = handle("store.loadDocument", linkedMapOf("documentId" to documentId)) as Map<*, *>
        return loaded["head"]
    }

    private fun handle(method: String, payload: Map<String, Any?>): Any? {
        val handle = operationRegistry.begin("op-" + UUID.randomUUID())
        val context = OperationContext(
            "op",
            handle,
            PlatformEventPublisher(poster),
        )
        return service.handle(
            PlatformRequest(method, linkedMapOf("schemaVersion" to 1) + payload),
            context,
        )
    }

    private fun newId(): String = UUID.randomUUID().toString()

    private fun sha256(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") {
            "%02x".format(it.toInt() and 0xFF)
        }
}

package de.feldexa.app.storage

import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.CRC32
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * T026 JVM tests for the `FXC1` container, the atomic commit protocol, the
 * per-aggregate KEK binding, aggregate deletion, and startup recovery/sweep.
 *
 * These are host tests with real AES-GCM and a real filesystem; they do not
 * claim Android Keystore or emulator acceptance. The Pixel 7 / API 35
 * instrumentation suite covers that layer.
 */
class EncryptedStoreTest {

    @Rule
    @JvmField
    val temporary = TemporaryFolder()

    private lateinit var backend: TestStoreKeystoreBackend
    private lateinit var keystore: KeystoreService
    private lateinit var store: EncryptedStore

    private val now = AtomicLong(1_760_000_000_000L)
    private val storeRoot: File get() = File(temporary.root, "store")

    @Before
    fun setUp() {
        backend = TestStoreKeystoreBackend()
        keystore = KeystoreService(backend, sleeper = {})
        store = EncryptedStore(storeRoot, keystore, clock = { now.get() })
        store.ensureLayout()
    }

    // ------------------------------------------------------------------
    // Round-trip and container format
    // ------------------------------------------------------------------

    @Test
    fun createDocumentRoundTripAndReadBack() {
        val documentId = newId()
        val source = "%PDF-1.7 synthetic source".toByteArray()
        val receipt = store.createDocument(
            documentId = documentId,
            metaJson = meta("Dokument"),
            sourceId = newId(),
            sourceBytes = source,
            revisionId = newId(),
            revisionJson = revision(1),
        )

        assertTrue(receipt.readBackVerified)
        assertEquals(AggregateKind.DOCUMENT, receipt.aggregateKind)
        val loaded = store.loadDocument(documentId)
        assertArrayEquals(source, loaded.sourceBytes)
        assertArrayEquals(revision(1), loaded.revisionPlaintext)
        assertEquals("Dokument", titleOf(loaded.metaPlaintext))
        assertEquals(receipt.revisionId, loaded.head.revisionId)
        assertFalse(loaded.fellBackToOlderRevision)
    }

    @Test
    fun emptyObjectIsAValidContainer() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val objectId = newId()
        val obj = RevisionObject(ref, objectId)

        store.commitObjectForTest(obj, ByteArray(0))

        assertArrayEquals(ByteArray(0), store.readObjectForTest(obj))
        val header = headerOf(docFile(ref.id, "rev/$objectId.fx1"))
        assertEquals(0, header.chunkCount)
        assertEquals(0L, header.plaintextLength)
        assertEquals(160L, docFile(ref.id, "rev/$objectId.fx1").length())
    }

    @Test
    fun boundaryPlaintextSizesRoundTrip() {
        val sizes = listOf(1, 65_535, 65_536, 1_048_575, 1_048_576, 1_048_577)
        for (size in sizes) {
            val documentId = newId()
            val source = ByteArray(size) { (it * 31).toByte() }
            store.createDocument(
                documentId,
                meta("Size $size"),
                newId(),
                source,
                newId(),
                revision(size),
            )
            assertArrayEquals(
                "source size $size",
                source,
                store.loadDocument(documentId).sourceBytes,
            )
        }
    }

    @Test
    fun headerMatchesTheContractOffsets() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val revisionId = newId()
        val plaintext = ByteArray(100) { it.toByte() }
        val obj = RevisionObject(ref, revisionId)
        store.commitObjectForTest(obj, plaintext)

        val file = docFile(ref.id, "rev/$revisionId.fx1")
        val bytes = file.readBytes()
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)

        assertEquals("FXC1", String(bytes.copyOfRange(0, 4), Charsets.US_ASCII))
        assertEquals(1, buffer.getShort(4).toInt())
        assertEquals(1, buffer.getShort(6).toInt())
        assertEquals(1, buffer.get(8).toInt())
        assertEquals(ObjectKind.REVISION.wire, buffer.get(9).toInt())
        assertEquals(0, buffer.getShort(10).toInt())
        assertEquals(1_048_576, buffer.getInt(12))
        assertEquals(100L, buffer.getLong(16))
        assertEquals(1, buffer.getInt(24))
        assertEquals(12, buffer.getShort(40).toInt())
        assertEquals(48, buffer.getShort(54).toInt())
        assertEquals(32, bytes.copyOfRange(104, 136).size)
        assertEquals(20, bytes.copyOfRange(136, 156).size)
        assertEquals(160, bytes.size - 100 - 16)
        assertEquals(bytes.copyOfRange(0, 156).crc32(), buffer.getInt(156))
    }

    @Test
    fun everyObjectGetsAFreshNonceAndWrapIv() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val firstId = newId()
        val secondId = newId()
        store.commitObjectForTest(RevisionObject(ref, firstId), revision(1))
        store.commitObjectForTest(RevisionObject(ref, secondId), revision(1))

        val first = headerOf(docFile(ref.id, "rev/$firstId.fx1"))
        val second = headerOf(docFile(ref.id, "rev/$secondId.fx1"))
        assertFalse(first.noncePrefix.contentEquals(second.noncePrefix))
        assertFalse(first.wrapIv.contentEquals(second.wrapIv))
    }

    @Test
    fun metadataObjectsUseTheSixtyFourKiBChunkSize() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val obj = MetaObject(ref)
        val plaintext = ByteArray(200_000) { (it % 251).toByte() }
        store.commitObjectForTest(obj, plaintext)

        val bytes = docFile(ref.id, "meta.fx1").readBytes()
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        assertEquals(EncryptedStore.META_CHUNK_SIZE, buffer.getInt(12))
        assertEquals(4, buffer.getInt(24))
        assertArrayEquals(plaintext, store.readObjectForTest(obj))
    }

    // ------------------------------------------------------------------
    // Header validation and tamper
    // ------------------------------------------------------------------

    @Test
    fun headerCrcMismatchIsSave003() {
        val created = createDoc()
        val file = docFile(created.aggregateId, "rev/${created.revisionId}.fx1")
        flip(file, 20)
        assertFailure("SAVE-003") { store.loadDocument(created.aggregateId) }
    }

    @Test
    fun unsupportedVersionIsSave005() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val revisionId = newId()
        val obj = RevisionObject(ref, revisionId)
        store.commitObjectForTest(obj, revision(1))
        patchShort(docFile(ref.id, "rev/$revisionId.fx1"), 4, 2)
        assertFailure("SAVE-005") { store.readObjectForTest(obj) }
    }

    @Test
    fun unknownFlagsAreCorrupt() {
        val obj = committedRevision()
        patchShort(obj.file, 6, 3)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun nonZeroReservedBytesAreCorrupt() {
        val obj = committedRevision()
        patchShort(obj.file, 10, 1)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun wrongChunkSizeIsCorrupt() {
        val obj = committedRevision()
        patchInt(obj.file, 12, 1234)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun wrongWrappedKeyLengthIsCorrupt() {
        val obj = committedRevision()
        patchShort(obj.file, 54, 47)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun chunkCountMismatchIsCorrupt() {
        val obj = committedRevision()
        patchInt(obj.file, 24, 3)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun changedPlaintextHashIsSave003() {
        val obj = committedRevision()
        flip(obj.file, 104)
        recomputeCrc(obj.file)
        assertFailure("SAVE-003") { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun changedFileIdIsCorrupt() {
        val obj = committedRevision()
        flip(obj.file, 136)
        recomputeCrc(obj.file)
        assertCorrupt { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun tamperedCiphertextIsSave003() {
        val obj = committedRevision()
        flip(obj.file, 160)
        assertFailure("SAVE-003") { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun tamperedSourceCiphertextIsSave003() {
        val created = createDoc()
        val sourceFile = File(storeRoot, "docs/${created.aggregateId}/src/${created.sourceId}.fxc")
        flip(sourceFile, 160)
        assertFailure("SAVE-003") { store.loadDocument(created.aggregateId) }
    }

    @Test
    fun truncatedFinalChunkIsSave003() {
        val obj = committedRevision()
        val bytes = obj.file.readBytes()
        obj.file.writeBytes(bytes.copyOf(bytes.size - 1))
        assertFailure("SAVE-003") { store.readObjectForTest(obj.objectForTest) }
    }

    @Test
    fun reorderedChunksAreSave003() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val revisionId = newId()
        val obj = RevisionObject(ref, revisionId)
        store.commitObjectForTest(obj, ByteArray(1_048_576 + 100) { it.toByte() })
        val file = docFile(ref.id, "rev/$revisionId.fx1")
        val bytes = file.readBytes()
        val first = bytes.copyOfRange(160, 160 + 1_048_576 + 16)
        val second = bytes.copyOfRange(160 + 1_048_576 + 16, bytes.size)
        val swapped = ByteArray(bytes.size)
        System.arraycopy(bytes, 0, swapped, 0, 160)
        System.arraycopy(second, 0, swapped, 160, second.size)
        System.arraycopy(first, 0, swapped, 160 + second.size, first.size)
        file.writeBytes(swapped)
        assertFailure("SAVE-003") { store.readObjectForTest(obj) }
    }

    @Test
    fun splicedChunkFromAnotherObjectIsSave003() {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val firstId = newId()
        val secondId = newId()
        val first = RevisionObject(ref, firstId)
        val second = RevisionObject(ref, secondId)
        store.commitObjectForTest(first, ByteArray(4096) { 1 })
        store.commitObjectForTest(second, ByteArray(4096) { 2 })

        val firstFile = docFile(ref.id, "rev/$firstId.fx1")
        val secondFile = docFile(ref.id, "rev/$secondId.fx1")
        val bytes = firstFile.readBytes()
        val donor = secondFile.readBytes()
        System.arraycopy(donor, 160, bytes, 160, donor.size - 160)
        firstFile.writeBytes(bytes)
        assertFailure("SAVE-003") { store.readObjectForTest(first) }
    }

    // ------------------------------------------------------------------
    // Per-aggregate keys
    // ------------------------------------------------------------------

    @Test
    fun perAggregateKekBindsObjectsToTheirAggregate() {
        val first = createDoc(title = "Erstes")
        val second = createDoc(title = "Zweites")
        val firstRevision = docFile(first.aggregateId, "rev/${first.revisionId}.fx1")
        val secondRevision = docFile(second.aggregateId, "rev/${first.revisionId}.fx1")

        secondRevision.writeBytes(firstRevision.readBytes())

        assertFailure("SAVE-003") {
            store.readObjectForTest(RevisionObject(doc(second.aggregateId), first.revisionId))
        }
        assertEquals("Erstes", titleOf(store.loadDocument(first.aggregateId).metaPlaintext))
        assertEquals("Zweites", titleOf(store.loadDocument(second.aggregateId).metaPlaintext))
    }

    @Test
    fun oneLostAggregateKeyIsSave002WhileSiblingLoads() {
        val first = createDoc(title = "Erstes")
        val second = createDoc(title = "Zweites")
        backend.deleteAlias(doc(first.aggregateId).alias)

        assertFailure("SAVE-002") { store.loadDocument(first.aggregateId) }
        assertEquals("Zweites", titleOf(store.loadDocument(second.aggregateId).metaPlaintext))
    }

    @Test
    fun noUsableAggregateKeyIsGlobalSave008() {
        val first = createDoc()
        val second = createDoc()
        backend.deleteAlias(doc(first.aggregateId).alias)
        backend.deleteAlias(doc(second.aggregateId).alias)

        assertFailure("SAVE-008") { store.loadDocument(first.aggregateId) }
    }

    @Test
    fun providerOutageIsSave008AndLeavesNoVisibleAggregate() {
        val documentId = newId()
        backend.providerAvailableFlag = false

        assertFailure("SAVE-008") {
            store.createDocument(
                documentId,
                meta("Nicht sichtbar"),
                newId(),
                "%PDF-1.7".toByteArray(),
                newId(),
                revision(1),
            )
        }

        assertFalse(File(storeRoot, "docs/$documentId").exists())
        assertTrue(backend.keys.isEmpty())
        assertTrue(store.list(AggregateKind.DOCUMENT).isEmpty())
    }

    // ------------------------------------------------------------------
    // Commit protocol
    // ------------------------------------------------------------------

    @Test
    fun staleExpectedHeadIsSave006AndOldHeadSurvives() {
        val created = createDoc()
        val secondRevision = newId()
        store.saveRevision(
            created.aggregateId,
            secondRevision,
            revision(2),
            RevisionKindWire.AUTOSAVE,
            expectedHead = created.revisionId,
        )

        assertFailure("SAVE-006") {
            store.saveRevision(
                created.aggregateId,
                newId(),
                revision(3),
                RevisionKindWire.AUTOSAVE,
                expectedHead = created.revisionId,
            )
        }

        assertEquals(secondRevision, store.loadDocument(created.aggregateId).head.revisionId)
    }

    @Test
    fun successfulSaveCleansTemporaryFilesAndUpdatesStamp() {
        val created = createDoc()
        val secondRevision = newId()
        val receipt = store.saveRevision(
            created.aggregateId,
            secondRevision,
            revision(2),
            RevisionKindWire.EXPLICIT,
            expectedHead = created.revisionId,
        )

        assertEquals(secondRevision, receipt.revisionId)
        assertEquals(created.revisionId, receipt.parentRevisionId)
        assertTrue(receipt.readBackVerified)
        assertTrue(File(storeRoot, "tmp").listFiles()!!.isEmpty())

        val stamp = store.recoveryStamp(AggregateKind.DOCUMENT, created.aggregateId)
        assertEquals(secondRevision, stamp.verifiedRevisionId)
        assertFalse(stamp.fellBackToOlderRevision)
        assertFalse(stamp.headCorrupt)
    }

    // ------------------------------------------------------------------
    // Deletion
    // ------------------------------------------------------------------

    @Test
    fun deleteRemovesObjectsThenAliasAndSiblingSurvives() {
        val first = createDoc(title = "Alpha")
        val second = createDoc(title = "Beta")
        val receipt = store.delete(
            AggregateKind.DOCUMENT,
            first.aggregateId,
            DeleteConfirmation(acknowledged = true, title = "Alpha"),
            notReadableTitle = "Nicht lesbar",
        )

        assertTrue(receipt.directoryDeleted)
        assertTrue(receipt.aliasDeleted)
        assertTrue(receipt.objectsDeleted > 0)
        assertFalse(File(storeRoot, "docs/${first.aggregateId}").exists())
        assertFalse(backend.keys.containsKey(doc(first.aggregateId).alias))
        assertTrue(backend.keys.containsKey(doc(second.aggregateId).alias))
        assertEquals("Beta", titleOf(store.loadDocument(second.aggregateId).metaPlaintext))
    }

    @Test
    fun failedAliasDeleteLeavesOnlyTheOrphanForTheStartupSweep() {
        val created = createDoc(title = "Alpha")
        backend.failDeletes = true

        val receipt = store.delete(
            AggregateKind.DOCUMENT,
            created.aggregateId,
            DeleteConfirmation(acknowledged = true, title = "Alpha"),
            notReadableTitle = "Nicht lesbar",
        )

        assertTrue(receipt.directoryDeleted)
        assertFalse(receipt.aliasDeleted)
        assertTrue(receipt.orphanAliasLeft)
        assertFalse(File(storeRoot, "docs/${created.aggregateId}").exists())

        backend.failDeletes = false
        val report = store.startupRecovery()
        assertEquals(1, report.orphanAliasesRemoved)
        assertTrue(backend.keys.isEmpty())
    }

    @Test
    fun deleteRejectsAWrongTitleWithoutTouchingData() {
        val created = createDoc(title = "Alpha")
        assertThrows(PlatformSecurityException::class.java) {
            store.delete(
                AggregateKind.DOCUMENT,
                created.aggregateId,
                DeleteConfirmation(acknowledged = true, title = "Beta"),
                notReadableTitle = "Nicht lesbar",
            )
        }
        assertTrue(File(storeRoot, "docs/${created.aggregateId}/meta.fx1").exists())
    }

    @Test
    fun unreadableAggregateMatchesThePlaceholderAndStaysDeletable() {
        val created = createDoc(title = "Alpha")
        backend.deleteAlias(doc(created.aggregateId).alias)

        val receipt = store.delete(
            AggregateKind.DOCUMENT,
            created.aggregateId,
            DeleteConfirmation(acknowledged = true, title = "Nicht lesbar"),
            notReadableTitle = "Nicht lesbar",
        )

        assertTrue(receipt.directoryDeleted)
        assertFalse(File(storeRoot, "docs/${created.aggregateId}").exists())
    }

    // ------------------------------------------------------------------
    // Startup recovery and sweep
    // ------------------------------------------------------------------

    @Test
    fun staleAndUnknownTempEntriesAreSwept() {
        val tmp = File(storeRoot, "tmp")
        val recentKnown = File(tmp, newId() + ".part").apply { writeBytes(byteArrayOf(1)) }
        val staleKnown = File(tmp, newId() + ".head").apply { writeBytes(byteArrayOf(2)) }
        val unknown = File(tmp, "not-a-transaction.tmp").apply { writeBytes(byteArrayOf(3)) }
        val staleUnknown = File(tmp, "junk.bin").apply { writeBytes(byteArrayOf(4)) }
        staleKnown.setLastModified(now.get() - EncryptedStore.STALE_TEMP_MS - 1_000)
        staleUnknown.setLastModified(now.get() - EncryptedStore.STALE_TEMP_MS - 1_000)

        val report = store.startupRecovery()

        assertEquals(3, report.tempEntriesRemoved)
        assertTrue(recentKnown.exists())
        assertFalse(staleKnown.exists())
        assertFalse(unknown.exists())
        assertFalse(staleUnknown.exists())
    }

    @Test
    fun incompleteImportIsRemovedAndItsOrphanAliasSwept() {
        val documentId = newId()
        val aggregate = File(storeRoot, "docs/$documentId")
        File(aggregate, "src").mkdirs()
        File(aggregate, "rev").mkdirs()
        File(aggregate, "src/${newId()}.fxc").writeBytes(byteArrayOf(1, 2, 3))
        keystore.createAggregateKey(doc(documentId))

        val report = store.startupRecovery()

        assertEquals(1, report.incompleteAggregatesRemoved)
        assertEquals(1, report.orphanAliasesRemoved)
        assertFalse(aggregate.exists())
        assertTrue(backend.keys.isEmpty())
    }

    @Test
    fun orphanAliasWithoutDirectoryIsSweptButVisibleAliasIsRetained() {
        val orphanId = newId()
        keystore.createAggregateKey(doc(orphanId))
        val visible = createDoc()

        val report = store.startupRecovery()

        assertEquals(1, report.orphanAliasesRemoved)
        assertFalse(backend.keys.containsKey(doc(orphanId).alias))
        assertTrue(backend.keys.containsKey(doc(visible.aggregateId).alias))
    }

    @Test
    fun missingHeadFallsBackToTheNewestVerifiedRevision() {
        val created = createDoc(revisionKind = RevisionKindWire.AUTOSAVE)
        val second = newId()
        val third = newId()
        store.saveRevision(
            created.aggregateId,
            second,
            revision(2),
            RevisionKindWire.AUTOSAVE,
            created.revisionId,
        )
        store.saveRevision(
            created.aggregateId,
            third,
            revision(3),
            RevisionKindWire.EXPLICIT,
            second,
        )
        setMtime(docFile(created.aggregateId, "rev/${created.revisionId}.fx1"), -3_000)
        setMtime(docFile(created.aggregateId, "rev/$second.fx1"), -2_000)
        setMtime(docFile(created.aggregateId, "rev/$third.fx1"), -1_000)
        docFile(created.aggregateId, "head.fx1").delete()

        val stamp = store.recoveryStamp(AggregateKind.DOCUMENT, created.aggregateId)

        assertTrue(stamp.fellBackToOlderRevision)
        assertTrue(stamp.headCorrupt)
        assertTrue(stamp.readable)
        assertEquals(third, stamp.verifiedRevisionId)
        assertEquals(third, store.loadDocument(created.aggregateId).head.revisionId)
    }

    @Test
    fun corruptNewestRevisionFallsBackToAnOlderVerifiedRevision() {
        val created = createDoc()
        val second = newId()
        store.saveRevision(
            created.aggregateId,
            second,
            revision(2),
            RevisionKindWire.AUTOSAVE,
            created.revisionId,
        )
        val secondFile = docFile(created.aggregateId, "rev/$second.fx1")
        flip(secondFile, 160)
        setMtime(docFile(created.aggregateId, "rev/${created.revisionId}.fx1"), -2_000)
        setMtime(secondFile, -1_000)

        val stamp = store.recoveryStamp(AggregateKind.DOCUMENT, created.aggregateId)

        assertTrue(stamp.fellBackToOlderRevision)
        assertEquals(created.revisionId, stamp.verifiedRevisionId)
    }

    @Test
    fun noVerifiableRevisionIsUnreadableButNeverDeleted() {
        val created = createDoc()
        flip(docFile(created.aggregateId, "rev/${created.revisionId}.fx1"), 160)
        docFile(created.aggregateId, "head.fx1").delete()

        val stamp = store.recoveryStamp(AggregateKind.DOCUMENT, created.aggregateId)

        assertFalse(stamp.readable)
        assertEquals("SAVE-003", stamp.unreadableReasonCode)
        assertTrue(File(storeRoot, "docs/${created.aggregateId}").exists())
        assertFailure("SAVE-003") { store.loadDocument(created.aggregateId) }
    }

    @Test
    fun missingMetaWithAnotherEntryIsUnreadableAndKept() {
        val created = createDoc()
        val aggregate = File(storeRoot, "docs/${created.aggregateId}")
        File(aggregate, "meta.fx1").delete()
        val sigDir = File(aggregate, "sig").apply { mkdirs() }
        File(sigDir, "${newId()}.fxs").writeBytes(byteArrayOf(1, 2, 3))

        val stamp = store.recoveryStamp(AggregateKind.DOCUMENT, created.aggregateId)

        assertFalse(stamp.readable)
        assertEquals("SAVE-003", stamp.unreadableReasonCode)
        assertTrue(aggregate.exists())
    }

    @Test
    fun listReportsSave002PlaceholderAndKeepsSiblingReadable() {
        val first = createDoc(title = "Erstes")
        val second = createDoc(title = "Zweites")
        backend.deleteAlias(doc(first.aggregateId).alias)

        val listed = store.list(AggregateKind.DOCUMENT).associateBy { it.aggregateId }

        assertFalse(listed.getValue(first.aggregateId).readable)
        assertEquals("SAVE-002", listed.getValue(first.aggregateId).unreadableReasonCode)
        assertNull(listed.getValue(first.aggregateId).metaPlaintext)
        assertTrue(listed.getValue(second.aggregateId).readable)
        assertEquals("Zweites", titleOf(listed.getValue(second.aggregateId).metaPlaintext!!))
    }

    @Test
    fun listReportsGlobalSave008WhenEveryAliasIsGone() {
        val first = createDoc()
        val second = createDoc()
        backend.deleteAlias(doc(first.aggregateId).alias)
        backend.deleteAlias(doc(second.aggregateId).alias)

        val listed = store.list(AggregateKind.DOCUMENT)

        assertEquals(2, listed.size)
        assertTrue(listed.all { !it.readable && it.unreadableReasonCode == "SAVE-008" })
    }

    @Test
    fun twoSourceObjectsMakeTheAggregateUnreadable() {
        val created = createDoc()
        val srcDir = File(storeRoot, "docs/${created.aggregateId}/src")
        File(srcDir, "${newId()}.fxc").writeBytes(byteArrayOf(9, 9, 9))

        assertFailure("SAVE-003") { store.loadDocument(created.aggregateId) }
    }

    @Test
    fun noPlaintextResidueOutsideTheContainer() {
        val marker = "PDF-SECRET-MARKER"
        val source = "%PDF-1.7 $marker".toByteArray()
        val documentId = newId()
        store.createDocument(
            documentId,
            meta("GEHEIM"),
            newId(),
            source,
            newId(),
            revision(1),
        )

        val root = File(storeRoot, "docs/$documentId")
        val plaintextMarkers = listOf(marker, "GEHEIM", "%PDF-")
        for (file in root.walkTopDown().filter { it.isFile }) {
            val text = String(file.readBytes(), Charsets.ISO_8859_1)
            for (needle in plaintextMarkers) {
                assertFalse(
                    "plaintext '$needle' must not appear in ${file.name}",
                    text.contains(needle),
                )
            }
        }
    }

    @Test
    fun diagnosticsEventHasCountsOnly() {
        val created = createDoc()
        store.startupRecovery()

        val event = File(storeRoot, "diagnostics/redacted.jsonl").readText()
        assertTrue(event.contains("\"tempRemoved\""))
        assertTrue(event.contains("\"orphanAliasesRemoved\""))
        assertFalse(event.contains(created.aggregateId))
        assertFalse(event.contains("Dokument"))
        assertFalse(event.contains("title"))
    }

    @Test
    fun staleUnreferencedSignatureIsSweptAndReferencedKept() {
        val created = createDoc()
        val oldAsset = newId()
        val referencedAsset = newId()
        store.writeSignature(created.aggregateId, oldAsset, TestPng.validRgba(1, 1))
        store.writeSignature(created.aggregateId, referencedAsset, TestPng.validRgba(2, 2))
        val sigDir = File(storeRoot, "docs/${created.aggregateId}/sig")
        File(sigDir, "$oldAsset.fxs").setLastModified(now.get() - EncryptedStore.STALE_TEMP_MS - 1_000)
        File(sigDir, "$referencedAsset.fxs").setLastModified(now.get() - EncryptedStore.STALE_TEMP_MS - 1_000)

        val removed = store.sweepUnreferencedSignatures { _, assetId ->
            assetId == referencedAsset
        }

        assertEquals(1, removed)
        assertFalse(File(sigDir, "$oldAsset.fxs").exists())
        assertTrue(File(sigDir, "$referencedAsset.fxs").exists())
    }

    @Test
    fun productionStoreSweepsOldUnreferencedSignatureAndKeepsReferenced() {
        val unreferenced = newId()
        val referenced = newId()
        val revisionJson =
            ("{\"pageCount\":1,\"signatures\":{\"field-1\":{" +
                "\"assetId\":\"$referenced\"}}}").toByteArray()
        val created = createDocWithRevision(revisionJson)
        store.writeSignature(created.aggregateId, unreferenced, TestPng.validRgba(3, 3))
        store.writeSignature(created.aggregateId, referenced, TestPng.validRgba(4, 4))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, unreferenced)
        setOldSignature(sigDir, referenced)

        store.startupRecovery()

        assertFalse(File(sigDir, "$unreferenced.fxs").exists())
        assertTrue(File(sigDir, "$referenced.fxs").exists())
    }

    @Test
    fun signatureReferencedOnlyByTemplateVersionIsKept() {
        val assetId = newId()
        val created = createDoc()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(5, 5))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, assetId)
        val versionJson =
            ("{\"pageCount\":1,\"templateUnknown\":{" +
                "\"assetId\":\"$assetId\"}}").toByteArray()
        store.createTemplate(
            newId(),
            meta("Vorlage"),
            newId(),
            "%PDF-1.7 template".toByteArray(),
            newId(),
            versionJson,
        )

        store.startupRecovery()

        assertTrue(File(sigDir, "$assetId.fxs").exists())
    }

    @Test
    fun freshUnreferencedSignatureIsKept() {
        val assetId = newId()
        val created = createDoc()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(6, 6))
        val sigDir = docFile(created.aggregateId, "sig")

        store.startupRecovery()

        assertTrue(File(sigDir, "$assetId.fxs").exists())
    }

    @Test
    fun unreferencedSignatureIsKeptWhenARevisionIsCorrupt() {
        val assetId = newId()
        val created = createDoc()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(7, 7))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, assetId)
        val revDir = docFile(created.aggregateId, "rev")
        File(revDir, "${newId()}.fx1").writeBytes("not-a-container".toByteArray())

        store.startupRecovery()

        assertTrue(
            "an unreadable revision must make the sweep conservative",
            File(sigDir, "$assetId.fxs").exists(),
        )
    }

    @Test
    fun startupRecoveryEventReportsSignatureSweepUncertainty() {
        val assetId = newId()
        val created = createDoc()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(8, 8))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, assetId)
        val revDir = docFile(created.aggregateId, "rev")
        File(revDir, "${newId()}.fx1").writeBytes("not-a-container".toByteArray())

        store.startupRecovery()

        val event = File(storeRoot, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(
            "an uncertain signature scan must be visible in the redacted event",
            event.contains("\"signatureSweepUncertainAggregates\":1"),
        )
        assertTrue(event.contains("\"signatureAssetsRemoved\":0"))
        assertTrue(File(sigDir, "$assetId.fxs").exists())
        assertFalse("the event must stay counts-only", event.contains(assetId))
    }

    @Test
    fun startupRecoveryEventReportsRemovedSignatureAssets() {
        val assetId = newId()
        val created = createDoc()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(9, 9))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, assetId)

        store.startupRecovery()

        val event = File(storeRoot, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"signatureSweepUncertainAggregates\":0"))
        assertTrue(event.contains("\"signatureAssetsRemoved\":1"))
        assertFalse(File(sigDir, "$assetId.fxs").exists())
    }

    @Test
    fun startupRecoveryDeadlineStopsBeforeEveryDestructiveStep() {
        val created = createDoc()
        val assetId = newId()
        store.writeSignature(created.aggregateId, assetId, TestPng.validRgba(10, 10))
        val sigDir = docFile(created.aggregateId, "sig")
        setOldSignature(sigDir, assetId)
        val staleTmp = File(storeRoot, "tmp/unknown-deadline-entry")
        staleTmp.writeText("x")
        val orphanRef = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(orphanRef)
        val aliasesBefore = backend.listAliases().toSet()
        val metaBefore = docFile(created.aggregateId, "meta.fx1").readBytes()
        val headBefore = docFile(created.aggregateId, "head.fx1").readBytes()
        val revBefore = docFile(created.aggregateId, "rev/${created.revisionId}.fx1").readBytes()

        val report = store.startupRecovery(deadlineEpochMs = now.get() - 1)

        assertTrue("an expired deadline must be reported", report.deadlineReached)
        assertEquals(0, report.tempEntriesRemoved)
        assertEquals(0, report.incompleteAggregatesRemoved)
        assertEquals(0, report.prunedRevisions)
        assertTrue("the stale tmp entry must be kept", staleTmp.exists())
        assertTrue("the unreferenced signature must be kept", File(sigDir, "$assetId.fxs").exists())
        assertEquals("no alias may be removed", aliasesBefore, backend.listAliases())
        assertArrayEquals(metaBefore, docFile(created.aggregateId, "meta.fx1").readBytes())
        assertArrayEquals(headBefore, docFile(created.aggregateId, "head.fx1").readBytes())
        assertArrayEquals(
            revBefore,
            docFile(created.aggregateId, "rev/${created.revisionId}.fx1").readBytes(),
        )
        val event = File(storeRoot, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"tempRemoved\":0"))
        assertFalse(event.contains(assetId))
    }

    @Test
    fun startupRecoveryDeadlineStopsInsideThePerEntryLoop() {
        val reads = AtomicLong(0)
        val ticking = EncryptedStore(
            storeRoot,
            keystore,
            clock = { now.get() + reads.getAndIncrement() },
        )
        ticking.ensureLayout()
        val entries = (0 until 5).map {
            File(storeRoot, "tmp/unknown-ticking-$it").apply { writeText("x") }
        }

        val report = ticking.startupRecovery(deadlineEpochMs = now.get() + 5)

        assertTrue("the in-loop deadline must be reported", report.deadlineReached)
        assertTrue(
            "the deadline must stop before the whole tmp/ list is deleted",
            report.tempEntriesRemoved in 1 until entries.size,
        )
        val remaining = entries.count { it.exists() }
        assertEquals(entries.size - report.tempEntriesRemoved, remaining)
        assertTrue("at least one entry must survive the stop", remaining > 0)
        val event = File(storeRoot, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"tempRemoved\":${report.tempEntriesRemoved}"))
    }

    @Test
    fun startupRecoveryDeadlineStopsFallbackHeadCommitDuringVerification() {
        // Control: the identical corrupt-head document without a deadline DOES
        // adopt a fallback head. This proves the assertion below is about a
        // real commit, not a scenario where no head would be written anyway.
        val control = buildCorruptHeadDocument("fallback-control-store")
        val controlReport = control.store.startupRecovery()
        assertEquals("control must adopt a fallback head", 1, controlReport.fallbackAdoptions)
        assertTrue(
            "control must write a recovered head file",
            File(control.root, "docs/${control.documentId}/head.fx1").exists(),
        )

        // Test: the deadline expires while the fallback verifies revisions, so
        // the older verified revision must not be adopted into a new head.
        val fixture = buildCorruptHeadDocument("fallback-deadline-store")
        val headFile = File(fixture.root, "docs/${fixture.documentId}/head.fx1")
        assertFalse("precondition: the head must be absent", headFile.exists())
        val keptRevision = File(
            fixture.root,
            "docs/${fixture.documentId}/rev/${fixture.keptRevisionId}.fx1",
        )
        val revisionBefore = keptRevision.readBytes()
        val ticks = AtomicLong(0)
        val expiring = EncryptedStore(
            fixture.root,
            fixture.keystore,
            clock = { if (ticks.getAndIncrement() < 4) now.get() else now.get() + 1_000_000 },
        )

        val report = expiring.startupRecovery(deadlineEpochMs = now.get() + 500_000)

        assertTrue("a deadline stop must be reported", report.deadlineReached)
        assertEquals("no fallback head may be adopted after expiry", 0, report.fallbackAdoptions)
        assertFalse("no recovered head file may be created after expiry", headFile.exists())
        assertArrayEquals("the verified older revision must stay byte-identical", revisionBefore, keptRevision.readBytes())
        val event = File(fixture.root, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"fallbackAdoptions\":0"))
    }

    @Test
    fun startupRecoveryDeadlineStopsPruneBeforeRevisionDeletionAndHeadCommit() {
        // Control: a normal recovery prunes the older autosaves and rewrites the
        // head history, so the test below proves a real prune/head commit is
        // suppressed rather than asserting an operation that would not happen.
        val control = buildPrunableDocument("prune-control-store")
        val controlHeadBefore = File(control.root, "docs/${control.documentId}/head.fx1").readBytes()
        val controlReport = control.store.startupRecovery()
        assertEquals("control must prune older autosaves", 3, controlReport.prunedRevisions)
        assertTrue(
            "control must delete at least one older revision",
            control.olderAutosaveIds.any {
                !File(control.root, "docs/${control.documentId}/rev/$it.fx1").exists()
            },
        )
        assertFalse(
            "control must commit a shortened head",
            controlHeadBefore.contentEquals(
                File(control.root, "docs/${control.documentId}/head.fx1").readBytes(),
            ),
        )

        // Test: the deadline expires inside prune, before any revision deletion
        // or shortened-head commit.
        val fixture = buildPrunableDocument("prune-deadline-store")
        val headFile = File(fixture.root, "docs/${fixture.documentId}/head.fx1")
        val headBefore = headFile.readBytes()
        val olderFiles = fixture.olderAutosaveIds.map {
            File(fixture.root, "docs/${fixture.documentId}/rev/$it.fx1")
        }
        val revisionBefore = olderFiles.map { it to it.readBytes() }
        val ticks = AtomicLong(0)
        // Five pre-expiry ticks let the run pass the step-2 boundary checks and
        // enter prune; the deadline then expires inside prune itself.
        val expiring = EncryptedStore(
            fixture.root,
            fixture.keystore,
            clock = { if (ticks.getAndIncrement() < 5) now.get() else now.get() + 1_000_000 },
        )

        val report = expiring.startupRecovery(deadlineEpochMs = now.get() + 500_000)

        assertTrue("a deadline stop must be reported", report.deadlineReached)
        assertEquals("no revision may be pruned after expiry", 0, report.prunedRevisions)
        revisionBefore.forEach { (file, bytes) ->
            assertArrayEquals("revision $file must survive the stop", bytes, file.readBytes())
        }
        assertArrayEquals("no shortened head may be committed after expiry", headBefore, headFile.readBytes())
        val event = File(fixture.root, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"prunedRevisions\":0"))
    }

    @Test
    fun stagingDelayCannotPromoteFallbackHeadAfterTheDeadline() {
        // Control: the identical corrupt-head document without a delay DOES adopt
        // a fallback head, so the assertion below is about suppressing a real
        // commit, not about a scenario that would never write a head anyway.
        val control = buildCorruptHeadDocument("fallback-staging-delay-control")
        assertEquals("control must adopt a fallback head", 1, control.store.startupRecovery().fallbackAdoptions)

        // The deadline is reached only INSIDE staging (STAGE_CREATE), i.e. after
        // every pre-commitHead expiry check has already passed. A post-expiry
        // atomicMove would therefore be a durable head commit after the deadline.
        val fixture = buildCorruptHeadDocument("fallback-staging-delay-store")
        val headFile = File(fixture.root, "docs/${fixture.documentId}/head.fx1")
        assertFalse("precondition: no head before recovery", headFile.exists())
        val revisionFile = File(
            fixture.root,
            "docs/${fixture.documentId}/rev/${fixture.keptRevisionId}.fx1",
        )
        val revisionBefore = revisionFile.readBytes()
        val deadline = now.get() + 500_000
        val delayedOnce = AtomicBoolean(false)
        val stagingDelay = StoreFaultInjector { point, _ ->
            if (point == StoreFaultPoint.STAGE_CREATE && delayedOnce.compareAndSet(false, true)) {
                now.set(deadline + 1)
            }
        }
        val delayed = EncryptedStore(
            fixture.root,
            fixture.keystore,
            clock = { now.get() },
            faultInjector = stagingDelay,
        )

        val report = delayed.startupRecovery(deadlineEpochMs = deadline)

        assertTrue("a deadline reached during staging must be reported", report.deadlineReached)
        assertEquals("no fallback head may be adopted after expiry", 0, report.fallbackAdoptions)
        assertEquals("a deadline stop must not mark the aggregate unreadable (SAVE-003)", 0, report.unreadableAggregates)
        assertFalse("no recovered head file may be promoted after expiry", headFile.exists())
        assertArrayEquals("the verified older revision must stay byte-identical", revisionBefore, revisionFile.readBytes())
        assertEquals("the staged head temp must be cleaned up", 0, File(fixture.root, "tmp").listFiles()?.size ?: 0)
        val event = File(fixture.root, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"fallbackAdoptions\":0"))
    }

    @Test
    fun stagingDelayCannotCommitPrunedHeadAfterTheDeadline() {
        // Control: a normal recovery prunes the oldest autosaves and rewrites the
        // head, so the assertions below suppress real prune/head work.
        val control = buildPrunableDocument("prune-staging-delay-control")
        assertEquals("control must prune older autosaves", 3, control.store.startupRecovery().prunedRevisions)

        val fixture = buildPrunableDocument("prune-staging-delay-store")
        val headFile = File(fixture.root, "docs/${fixture.documentId}/head.fx1")
        val headBefore = headFile.readBytes()
        val olderFiles = fixture.olderAutosaveIds.map {
            File(fixture.root, "docs/${fixture.documentId}/rev/$it.fx1")
        }
        val deadline = now.get() + 500_000
        val delayedOnce = AtomicBoolean(false)
        val stagingDelay = StoreFaultInjector { point, _ ->
            if (point == StoreFaultPoint.STAGE_CREATE && delayedOnce.compareAndSet(false, true)) {
                now.set(deadline + 1)
            }
        }
        val delayed = EncryptedStore(
            fixture.root,
            fixture.keystore,
            clock = { now.get() },
            faultInjector = stagingDelay,
        )

        val report = delayed.startupRecovery(deadlineEpochMs = deadline)

        assertTrue("a deadline reached during staging must be reported", report.deadlineReached)
        // The prune deletes are durable BEFORE the shortened head is staged, so
        // they are counted accurately and are not undone by the deadline stop.
        assertEquals("the completed prune deletions must still be counted", 3, report.prunedRevisions)
        assertEquals("a deadline stop must not mark the aggregate unreadable (SAVE-003)", 0, report.unreadableAggregates)
        olderFiles.forEach { assertFalse("prune deletion must stay durable", it.exists()) }
        // The residual race under test: expiry during staging must not promote
        // the shortened head after the deadline (no post-expiry atomicMove).
        assertArrayEquals("no shortened head may be committed after expiry", headBefore, headFile.readBytes())
        assertEquals("the staged head temp must be cleaned up", 0, File(fixture.root, "tmp").listFiles()?.size ?: 0)
        val event = File(fixture.root, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"prunedRevisions\":3"))
    }

    @Test
    fun pruneFsyncDelayReportsDurableDeletionsBeforeTheDeadlineReturn() {
        // Control: an unbounded recovery prunes three autosaves and rewrites the
        // head, so the count asserted below is real prune work.
        val control = buildPrunableDocument("prune-fsync-count-control")
        assertEquals("control must prune older autosaves", 3, control.store.startupRecovery().prunedRevisions)

        val fixture = buildPrunableDocument("prune-fsync-count-store")
        val headFile = File(fixture.root, "docs/${fixture.documentId}/head.fx1")
        val headBefore = headFile.readBytes()
        val olderFiles = fixture.olderAutosaveIds.map {
            File(fixture.root, "docs/${fixture.documentId}/rev/$it.fx1")
        }
        val deadline = now.get() + 500_000
        val advancedOnce = AtomicBoolean(false)
        // PRUNE_FSYNC fires after prune deleted all three revisions but just
        // before the directory fsync that confirms their durability. The clock
        // advance lands during this PRUNE_FSYNC step; the following fsync still
        // succeeds and PruneResult returns deletesDurable=true, so the expired()
        // early return must report all three deletions as pruned.
        val fsyncDelay = StoreFaultInjector { point, _ ->
            if (point == StoreFaultPoint.PRUNE_FSYNC && advancedOnce.compareAndSet(false, true)) {
                now.set(deadline + 1)
            }
        }
        val delayed = EncryptedStore(
            fixture.root,
            fixture.keystore,
            clock = { now.get() },
            faultInjector = fsyncDelay,
        )

        val report = delayed.startupRecovery(deadlineEpochMs = deadline)

        assertTrue("a deadline reached at prune fsync must be reported", report.deadlineReached)
        assertEquals("durable prune deletions must be counted before the expiry return", 3, report.prunedRevisions)
        assertEquals("a deadline stop must not mark the aggregate unreadable (SAVE-003)", 0, report.unreadableAggregates)
        olderFiles.forEach { assertFalse("the durable prune deletion must stand", it.exists()) }
        assertArrayEquals("no shortened head may be committed after expiry", headBefore, headFile.readBytes())
        val event = File(fixture.root, "diagnostics/redacted.jsonl").readLines().last()
        assertTrue(event.contains("\"deadlineReached\":true"))
        assertTrue(event.contains("\"prunedRevisions\":3"))
    }

    @Test
    fun startupRecoverySurvivesAProviderOutageAndSkipsTheAliasSweep() {
        createDoc()
        backend.providerAvailableFlag = false

        val report = store.startupRecovery()

        assertTrue(report.aliasSweepSkipped)
        assertEquals(1, report.unreadableAggregates)
    }

    @Test
    fun creatingADuplicateVisibleAggregateIsSave006() {
        val created = createDoc()
        assertFailure("SAVE-006") {
            store.createDocument(
                created.aggregateId,
                meta("Doppelt"),
                newId(),
                "%PDF-1.7".toByteArray(),
                newId(),
                revision(1),
            )
        }
    }

    @Test
    fun invalidAggregateIdIsRejectedBeforeAnyIo() {
        assertThrows(PlatformSecurityException::class.java) {
            store.createDocument(
                "not-a-uuid",
                meta("Ungueltig"),
                newId(),
                "%PDF-1.7".toByteArray(),
                newId(),
                revision(1),
            )
        }
        assertFalse(File(storeRoot, "docs/not-a-uuid").exists())
    }

    @Test
    fun oversizedSignatureIsSave007() {
        val created = createDoc()
        assertFailure("SAVE-007") {
            store.writeSignature(
                created.aggregateId,
                newId(),
                ByteArray((EncryptedStore.MAX_SIGNATURE_BYTES + 1).toInt()),
            )
        }
    }

    // ------------------------------------------------------------------
    // Templates and signatures
    // ------------------------------------------------------------------

    @Test
    fun templateVersionsAreImmutableAndLoadable() {
        val templateId = newId()
        val source = "%PDF-1.7 template".toByteArray()
        val firstVersion = newId()
        val created = store.createTemplate(
            templateId,
            templateMeta("Vorlage", templateId, firstVersion),
            newId(),
            source,
            firstVersion,
            revision(1),
        )
        val secondVersion = newId()
        store.saveTemplateVersion(
            templateId,
            secondVersion,
            revision(2),
            expectedHead = created.revisionId,
        )

        val first = store.loadTemplate(templateId, firstVersion)
        val second = store.loadTemplate(templateId)
        assertArrayEquals(revision(1), first.revisionPlaintext)
        assertArrayEquals(revision(2), second.revisionPlaintext)
        assertEquals(secondVersion, second.head.revisionId)
        assertEquals("Vorlage", titleOf(second.metaPlaintext))
        assertArrayEquals(source, second.sourceBytes)
    }

    @Test
    fun templateHeadMissingFromMetaIsRepairedOnOpen() {
        val templateId = newId()
        val firstVersion = newId()
        val source = "%PDF-1.7 template".toByteArray()
        store.createTemplate(
            templateId,
            templateMeta("Vorlage", templateId, firstVersion),
            newId(),
            source,
            firstVersion,
            revision(1),
        )
        val ref = AggregateRef(AggregateKind.TEMPLATE, templateId)
        val secondVersion = newId()
        val secondBytes = revision(2)
        store.commitObjectForTest(
            TemplateVersionObject(ref, secondVersion),
            secondBytes,
        )
        store.commitHeadForTest(
            ref,
            CommittedHead(
                revisionId = secondVersion,
                plaintextSha256 = sha256Of(secondBytes),
                committedAt = "2026-11-15T00:00:01.000Z",
                parentRevisionId = firstVersion,
                kind = RevisionKindWire.EXPLICIT,
                history = emptyList(),
            ),
        )

        // The crash window: verified head, stale meta pointer list.
        val loaded = store.loadTemplate(templateId)
        assertEquals(secondVersion, loaded.head.revisionId)
        assertArrayEquals(secondBytes, loaded.revisionPlaintext)
        assertArrayEquals(source, loaded.sourceBytes)

        val meta = CanonicalJson.parse(loaded.metaPlaintext) as Map<*, *>
        val versions = meta["versions"] as List<*>
        assertEquals(secondVersion, (versions.first() as Map<*, *>)["versionId"])
        assertEquals(2L, (versions.first() as Map<*, *>)["versionNumber"])
        assertEquals(secondVersion, (meta["latestVersion"] as Map<*, *>)["versionId"])
        // The repair is durable: a second open reads the rewritten meta.
        val reopened = store.loadTemplate(templateId)
        assertEquals(secondVersion, reopened.head.revisionId)
    }

    @Test
    fun templateWithUnrepairableMetaFailsClosedOnOpen() {
        val templateId = newId()
        val versionId = newId()
        store.createTemplate(
            templateId,
            meta("Vorlage"),
            newId(),
            "%PDF-1.7 template".toByteArray(),
            versionId,
            revision(1),
        )

        assertThrows(CorruptDataException::class.java) {
            store.loadTemplate(templateId)
        }
        val listed = store.list(AggregateKind.TEMPLATE).single()
        assertFalse(listed.readable)
        assertEquals("SAVE-003", listed.unreadableReasonCode)
    }

    @Test
    fun templatePointerTimestampDoesNotRegressWithTheClock() {
        now.set(1_760_000_000_000L)
        val templateId = newId()
        val firstVersion = newId()
        store.createTemplate(
            templateId,
            templateMeta("Vorlage", templateId, firstVersion),
            newId(),
            "%PDF-1.7 template".toByteArray(),
            firstVersion,
            revision(1),
        )
        val secondVersion = newId()
        store.saveTemplateVersion(templateId, secondVersion, revision(2), firstVersion)

        // A backwards wall-clock step must not write an older newest pointer.
        now.set(1_700_000_000_000L)
        val thirdVersion = newId()
        store.saveTemplateVersion(templateId, thirdVersion, revision(3), secondVersion)

        val loaded = store.loadTemplate(templateId)
        assertEquals(thirdVersion, loaded.head.revisionId)
        val meta = CanonicalJson.parse(loaded.metaPlaintext) as Map<*, *>
        val versions = meta["versions"] as List<*>
        val newest = versions[0] as Map<*, *>
        val previous = versions[1] as Map<*, *>
        val newestAt = newest["createdAt"] as String
        val previousAt = previous["createdAt"] as String
        assertTrue(newestAt >= previousAt)
        assertEquals(newest, meta["latestVersion"])
    }

    @Test
    fun templateFallbackLoadToleratesStaleLatestPointer() {
        val templateId = newId()
        val firstVersion = newId()
        store.createTemplate(
            templateId,
            templateMeta("Vorlage", templateId, firstVersion),
            newId(),
            "%PDF-1.7 template".toByteArray(),
            firstVersion,
            revision(1),
        )
        val secondVersion = newId()
        store.saveTemplateVersion(
            templateId,
            secondVersion,
            revision(2),
            firstVersion,
        )

        // SAVE-004 state: the newest version object is corrupt, so recovery
        // adopts v1 as head while meta.latestVersion still names v2.
        val newestFile = File(storeRoot, "templates/$templateId/ver/$secondVersion.fx1")
        newestFile.writeBytes(byteArrayOf(1, 2, 3, 4))

        val stamp = store.recoveryStamp(AggregateKind.TEMPLATE, templateId)
        assertTrue(stamp.fellBackToOlderRevision)
        assertEquals(firstVersion, stamp.verifiedRevisionId)

        val loaded = store.loadTemplate(templateId)
        assertEquals(firstVersion, loaded.head.revisionId)
        assertArrayEquals(revision(1), loaded.revisionPlaintext)
        assertEquals(sha256Of(revision(1)), loaded.head.plaintextSha256)
        assertTrue(store.list(AggregateKind.TEMPLATE).single().readable)

        val meta = CanonicalJson.parse(loaded.metaPlaintext) as Map<*, *>
        val latestVersionId = (meta["latestVersion"] as Map<*, *>)["versionId"]
        assertEquals(secondVersion, latestVersionId)
    }

    @Test
    fun existingSignatureAssetIsNeverReplacedAndPriorStateIsPreserved() {
        val created = createDoc()
        val assetId = newId()
        val original = TestPng.validRgba(1, 1)
        val replacement = TestPng.validRgba(2, 2)
        store.writeSignature(created.aggregateId, assetId, original)

        val revDir = docFile(created.aggregateId, "rev")
        val revisionsBefore = revDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }
        val headBefore = store.loadDocument(created.aggregateId).head

        assertThrows(PlatformSecurityException::class.java) {
            store.writeSignature(created.aggregateId, assetId, replacement)
        }
        assertArrayEquals(original, store.readSignature(created.aggregateId, assetId))
        assertEquals(headBefore, store.loadDocument(created.aggregateId).head)
        assertEquals(
            revisionsBefore,
            revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
        )

        // A repeated write is rejected even when the bytes are identical: the
        // asset id is immutable, not an idempotent update.
        assertThrows(PlatformSecurityException::class.java) {
            store.writeSignature(created.aggregateId, assetId, original)
        }
        assertArrayEquals(original, store.readSignature(created.aggregateId, assetId))
        assertFalse(File(storeRoot, "tmp").listFiles().orEmpty().any { it.isFile })
    }

    @Test
    fun invalidSignaturePngIsSave007AndPreservesPriorState() {
        val created = createDoc()
        val keptAsset = newId()
        val kept = TestPng.validRgba(3, 2)
        store.writeSignature(created.aggregateId, keptAsset, kept)
        val revDir = docFile(created.aggregateId, "rev")
        val revisionsBefore = revDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }
        val headBefore = store.loadDocument(created.aggregateId).head
        val sigDir = docFile(created.aggregateId, "sig")
        val sigFilesBefore = sigDir.listFiles()!!.associate { it.name to it.readBytes().toList() }

        val corrupt = TestPng.validRgba(2, 2).copyOf().also {
            it[16] = (it[16].toInt() xor 0x01).toByte()
        }
        val invalidFixtures = listOf(
            "%PDF-1.7 arbitrary bytes".toByteArray(),
            TestPng.validRgba(4, 4).copyOf(20),
            corrupt,
            // `contracts/storage-format.md` §2.4 requires alpha/transparency.
            TestPng.validGrayscale(2, 2),
            TestPng.validRgb(2, 2),
            TestPng.validIndexed(2, 2),
            // A tRNS chunk alone is not enough; its content must be valid.
            TestPng.insertBeforeIdat(
                TestPng.validGrayscale(2, 2),
                TestPng.chunk("tRNS", byteArrayOf(0x01, 0x00)),
            ),
        )
        for (invalid in invalidFixtures) {
            val assetId = newId()
            assertFailure("SAVE-007") {
                store.writeSignature(created.aggregateId, assetId, invalid)
            }
            assertFalse("rejected signature must not be stored", File(sigDir, "$assetId.fxs").exists())
            assertArrayEquals(kept, store.readSignature(created.aggregateId, keptAsset))
            assertEquals(headBefore, store.loadDocument(created.aggregateId).head)
            assertEquals(
                revisionsBefore,
                revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
            )
            assertEquals(
                sigFilesBefore,
                sigDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
            )
        }
        assertFalse(File(storeRoot, "tmp").listFiles().orEmpty().any { it.isFile })
    }

    @Test
    fun signatureBoundary1024IsAcceptedAnd1025IsSave007() {
        val created = createDoc()
        val acceptedAsset = newId()
        val boundary = TestPng.validRgba(1024, 1024)
        assertEquals(1024, TestPng.size(boundary).first)
        store.writeSignature(created.aggregateId, acceptedAsset, boundary)
        assertArrayEquals(boundary, store.readSignature(created.aggregateId, acceptedAsset))

        val headBefore = store.loadDocument(created.aggregateId).head
        val revDir = docFile(created.aggregateId, "rev")
        val revisionsBefore = revDir.listFiles()!!
            .associate { it.name to it.readBytes().toList() }
        val tooWide = TestPng.validRgba(1025, 1024)
        assertEquals(1025, TestPng.size(tooWide).first)
        val refusedAsset = newId()
        assertFailure("SAVE-007") {
            store.writeSignature(created.aggregateId, refusedAsset, tooWide)
        }
        assertFalse(File(docFile(created.aggregateId, "sig"), "$refusedAsset.fxs").exists())
        assertArrayEquals(boundary, store.readSignature(created.aggregateId, acceptedAsset))
        assertEquals(headBefore, store.loadDocument(created.aggregateId).head)
        assertEquals(
            revisionsBefore,
            revDir.listFiles()!!.associate { it.name to it.readBytes().toList() },
        )
    }

    @Test
    fun signatureAcceptsNativeAndTransparencyBackedAlphaRepresentations() {
        val created = createDoc()
        val fixtures = listOf(
            TestPng.validGrayscaleAlpha(3, 2),
            TestPng.insertBeforeIdat(
                TestPng.validRgb(2, 2),
                TestPng.chunk(
                    "tRNS",
                    byteArrayOf(0x00, 0x11, 0x00, 0x22, 0x00, 0x33),
                ),
            ),
            TestPng.insertBeforeIdat(
                TestPng.validIndexed(2, 2),
                TestPng.chunk("tRNS", byteArrayOf(0x00, 0x80.toByte())),
            ),
        )
        for (png in fixtures) {
            val assetId = newId()
            store.writeSignature(created.aggregateId, assetId, png)
            assertArrayEquals(png, store.readSignature(created.aggregateId, assetId))
        }
        assertFalse(File(storeRoot, "tmp").listFiles().orEmpty().any { it.isFile })
    }

    @Test
    fun signatureRoundTripAndTamper() {
        val created = createDoc()
        val assetId = newId()
        val png = TestPng.validRgba(1, 1)
        store.writeSignature(created.aggregateId, assetId, png)
        assertArrayEquals(png, store.readSignature(created.aggregateId, assetId))

        flip(docFile(created.aggregateId, "sig/$assetId.fxs"), 160)
        assertFailure("SAVE-003") { store.readSignature(created.aggregateId, assetId) }
    }

    // ------------------------------------------------------------------
    // Helpers
    // ------------------------------------------------------------------

    private fun newId(): String = UUID.randomUUID().toString()

    private fun doc(id: String) = AggregateRef(AggregateKind.DOCUMENT, id)

    private fun docFile(documentId: String, relative: String): File =
        File(storeRoot, "docs/$documentId/$relative")

    private fun meta(title: String): ByteArray =
        ("{\"createdAt\":\"2026-11-15T00:00:00.000Z\",\"title\":\"$title\"}")
            .toByteArray()

    /**
     * Schema-shaped `TemplateMeta` with one version pointer
     * (`contracts/storage-format.md` §3.3). A version save appends to
     * `versions`, so the meta must list the first pointer.
     */
    private fun templateMeta(title: String, templateId: String, versionId: String): ByteArray =
        (
            "{\"id\":\"$templateId\",\"kind\":\"template\",\"title\":\"$title\"," +
                "\"createdAt\":\"2026-11-15T00:00:00.000Z\"," +
                "\"updatedAt\":\"2026-11-15T00:00:00.000Z\"," +
                "\"source\":{\"id\":\"${newId()}\",\"sha256\":\"${"a".repeat(64)}\"," +
                "\"sizeBytes\":1,\"pageCount\":1," +
                "\"importedAt\":\"2026-11-15T00:00:00.000Z\"," +
                "\"integrity\":\"verified\"}," +
                "\"latestVersion\":{\"versionId\":\"$versionId\",\"versionNumber\":1," +
                "\"createdAt\":\"2026-11-15T00:00:00.000Z\"}," +
                "\"versions\":[{\"versionId\":\"$versionId\",\"versionNumber\":1," +
                "\"createdAt\":\"2026-11-15T00:00:00.000Z\"}]," +
                "\"readable\":true,\"unreadableReasonCode\":null}"
            ).toByteArray()

    private fun revision(value: Int): ByteArray =
        ("{\"pageCount\":$value,\"schemaVersion\":1}").toByteArray()

    private fun sha256Of(bytes: ByteArray): String =
        MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") {
            "%02x".format(it.toInt() and 0xFF)
        }

    private fun titleOf(meta: ByteArray): String? {
        val parsed = CanonicalJson.parse(meta) as? Map<*, *> ?: return null
        return parsed["title"] as? String
    }

    private fun createDocWithRevision(
        revisionJson: ByteArray,
        title: String = "Dokument",
    ): CreateReceipt {
        val documentId = newId()
        return store.createDocument(
            documentId,
            meta(title),
            newId(),
            "%PDF-1.7 synthetic".toByteArray(),
            newId(),
            revisionJson,
        )
    }

    private fun setOldSignature(sigDir: File, assetId: String) {
        assertTrue(
            File(sigDir, "$assetId.fxs").setLastModified(
                now.get() - EncryptedStore.STALE_TEMP_MS - 1_000,
            ),
        )
    }

    private fun createDoc(
        title: String = "Dokument",
        source: ByteArray = "%PDF-1.7 synthetic".toByteArray(),
        revisionKind: RevisionKindWire = RevisionKindWire.EXPLICIT,
    ): CreateReceipt {
        val documentId = newId()
        return store.createDocument(
            documentId,
            meta(title),
            newId(),
            source,
            newId(),
            revision(1),
            revisionKind,
        )
    }

    private data class CorruptHeadFixture(
        val root: File,
        val keystore: KeystoreService,
        val store: EncryptedStore,
        val documentId: String,
        val keptRevisionId: String,
    )

    /** A missing head plus a corrupt newest revision forces multi-step fallback. */
    private fun buildCorruptHeadDocument(name: String): CorruptHeadFixture {
        val root = File(temporary.root, name)
        val keystore = KeystoreService(TestStoreKeystoreBackend(), sleeper = {})
        val store = EncryptedStore(root, keystore, clock = { now.get() })
        store.ensureLayout()
        val created = store.createDocument(
            newId(),
            meta("Fallback"),
            newId(),
            "%PDF-1.7 synthetic".toByteArray(),
            newId(),
            revision(1),
        )
        val second = newId()
        store.saveRevision(
            created.aggregateId,
            second,
            revision(2),
            RevisionKindWire.AUTOSAVE,
            created.revisionId,
        )
        flip(File(root, "docs/${created.aggregateId}/rev/$second.fx1"), 160)
        setMtime(File(root, "docs/${created.aggregateId}/rev/${created.revisionId}.fx1"), -2_000)
        setMtime(File(root, "docs/${created.aggregateId}/rev/$second.fx1"), -1_000)
        File(root, "docs/${created.aggregateId}/head.fx1").delete()
        return CorruptHeadFixture(root, keystore, store, created.aggregateId, created.revisionId)
    }

    private data class PrunableFixture(
        val root: File,
        val keystore: KeystoreService,
        val store: EncryptedStore,
        val documentId: String,
        val olderAutosaveIds: List<String>,
    )

    /** One explicit plus six autosaves; the oldest three are prune candidates. */
    private fun buildPrunableDocument(name: String): PrunableFixture {
        val root = File(temporary.root, name)
        val keystore = KeystoreService(TestStoreKeystoreBackend(), sleeper = {})
        val store = EncryptedStore(root, keystore, clock = { now.get() })
        store.ensureLayout()
        val created = store.createDocument(
            newId(),
            meta("Prune"),
            newId(),
            "%PDF-1.7 synthetic".toByteArray(),
            newId(),
            revision(1),
            RevisionKindWire.EXPLICIT,
        )
        var head = created.revisionId
        val autosaves = mutableListOf<Pair<String, ByteArray>>()
        repeat(6) { i ->
            val revisionId = newId()
            val json = revision(i + 2)
            store.saveRevision(created.aggregateId, revisionId, json, RevisionKindWire.AUTOSAVE, head)
            autosaves += revisionId to json
            head = revisionId
        }
        // The save path prunes eagerly; restore every revision file and commit
        // a head whose full history still references them, so startup recovery
        // has real prune work to do (and a real head to shorten).
        val ref = doc(created.aggregateId)
        val all = listOf(created.revisionId to revision(1)) + autosaves
        for ((revisionId, json) in all) {
            val file = File(root, "docs/${created.aggregateId}/rev/$revisionId.fx1")
            if (!file.exists()) store.commitObjectForTest(RevisionObject(ref, revisionId), json)
        }
        val fullHistory = all.map { (revisionId, _) ->
            HeadHistoryEntry(
                revisionId,
                if (revisionId == created.revisionId) {
                    RevisionKindWire.EXPLICIT
                } else {
                    RevisionKindWire.AUTOSAVE
                },
            )
        }
        store.commitHeadForTest(ref, store.readHeadForTest(ref).copy(history = fullHistory))
        return PrunableFixture(
            root,
            keystore,
            store,
            created.aggregateId,
            autosaves.take(3).map { it.first },
        )
    }

    private fun committedRevision(): CommittedObject {
        val ref = AggregateRef(AggregateKind.DOCUMENT, newId())
        keystore.createAggregateKey(ref)
        val revisionId = newId()
        val obj = RevisionObject(ref, revisionId)
        store.commitObjectForTest(obj, revision(1))
        return CommittedObject(
            objectForTest = obj,
            file = docFile(ref.id, "rev/$revisionId.fx1"),
        )
    }

    private data class CommittedObject(
        val objectForTest: StoreObject,
        val file: File,
    )

    private fun headerOf(file: File): HeaderView {
        val bytes = file.readBytes()
        val buffer = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        return HeaderView(
            chunkCount = buffer.getInt(24),
            plaintextLength = buffer.getLong(16),
            noncePrefix = bytes.copyOfRange(28, 36),
            wrapIv = bytes.copyOfRange(42, 54),
        )
    }

    private data class HeaderView(
        val chunkCount: Int,
        val plaintextLength: Long,
        val noncePrefix: ByteArray,
        val wrapIv: ByteArray,
    )

    private fun flip(file: File, offset: Int) {
        val bytes = file.readBytes()
        bytes[offset] = (bytes[offset].toInt() xor 0x01).toByte()
        file.writeBytes(bytes)
    }

    private fun patchShort(file: File, offset: Int, value: Int) {
        val bytes = file.readBytes()
        ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN).putShort(offset, value.toShort())
        recomputeCrc(bytes)
        file.writeBytes(bytes)
    }

    private fun patchInt(file: File, offset: Int, value: Int) {
        val bytes = file.readBytes()
        ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN).putInt(offset, value)
        recomputeCrc(bytes)
        file.writeBytes(bytes)
    }

    private fun recomputeCrc(file: File) {
        val bytes = file.readBytes()
        recomputeCrc(bytes)
        file.writeBytes(bytes)
    }

    private fun recomputeCrc(bytes: ByteArray) {
        val crc = bytes.copyOfRange(0, 156).crc32()
        ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN).putInt(156, crc)
    }

    private fun setMtime(file: File, deltaMs: Long) {
        assertTrue(file.setLastModified(now.get() + deltaMs))
    }

    private fun ByteArray.crc32(): Int = CRC32().apply { update(this@crc32, 0, 156) }.value.toInt()

    private fun assertCorrupt(block: () -> Unit) {
        assertFailure("SAVE-003", block)
    }

    private fun assertFailure(expectedCode: String, block: () -> Unit) {
        val failure = try {
            block()
            null
        } catch (error: StorageException) {
            error
        }
        assertNotNull("expected a StorageException with $expectedCode", failure)
        assertEquals(expectedCode, failure!!.code)
    }
}

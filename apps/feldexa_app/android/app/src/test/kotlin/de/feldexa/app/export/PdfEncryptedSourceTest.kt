package de.feldexa.app.export

import com.tom_roush.pdfbox.multipdf.PDFMergerUtility
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import de.feldexa.app.pdf.PdfTestDocuments
import java.io.ByteArrayOutputStream
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * T403 regression: a permission-encrypted source (empty user password) is
 * readable and mergeable into an unencrypted output.
 *
 * Official forms such as the Bavarian Wohngeld application are AES-encrypted
 * with an empty user password and permission flags only. The import accepts
 * them (a non-empty user password is still rejected), and the export copies the
 * decrypted pages into a new output instead of failing with `EXP-005`.
 *
 * The full export service cannot run in a host-JVM unit test because
 * PDFBox-Android resolves its predefined CMaps from Android assets; the
 * end-to-end export regression is the EMULATOR Wohngeld qualification
 * (`integration_test/android_wohngeld_qualification_test.dart`). This test
 * pins the PDFBox capability and the output invariant the service relies on.
 *
 * Evidence class `NONE`: host JVM, synthetic PDF, no Android runtime.
 */
class PdfEncryptedSourceTest {

    @Test
    fun `merges a permission-encrypted source into an unencrypted output`() {
        val source = encrypted(pages = 2, userPassword = "", ownerPassword = "synthetic-owner")

        PDDocument.load(source).use { encryptedSource ->
            assertTrue(
                "PDFBox must open a permission-encrypted PDF without a password",
                encryptedSource.isEncrypted,
            )
            assertEquals(2, encryptedSource.numberOfPages)

            PDDocument().use { output ->
                PDFMergerUtility().appendDocument(output, encryptedSource)
                assertEquals(2, output.numberOfPages)
                assertFalse("the merged output must not be encrypted", output.isEncrypted)

                val bytes = ByteArrayOutputStream().use { stream ->
                    output.save(stream)
                    stream.toByteArray()
                }
                assertFalse(
                    "the merged output must not carry /Encrypt",
                    indexOf(bytes, "/Encrypt".toByteArray(Charsets.US_ASCII)) >= 0,
                )
                PDDocument.load(bytes).use { reloaded ->
                    assertFalse(reloaded.isEncrypted)
                    assertEquals(2, reloaded.numberOfPages)
                }
            }
        }
    }

    @Test
    fun `still rejects a non-empty user password`() {
        val source = encrypted(
            pages = 1,
            userPassword = "synthetic-user",
            ownerPassword = "synthetic-owner",
        )
        assertThrows(InvalidPasswordException::class.java) {
            PDDocument.load(source).close()
        }
    }

    private fun encrypted(
        pages: Int,
        userPassword: String,
        ownerPassword: String,
    ): ByteArray {
        val plain = PdfTestDocuments.pages(pages)
        return PDDocument.load(plain).use { document ->
            val policy = StandardProtectionPolicy(
                ownerPassword,
                userPassword,
                AccessPermission(),
            )
            policy.encryptionKeyLength = 128
            document.protect(policy)
            ByteArrayOutputStream().use { stream ->
                document.save(stream)
                stream.toByteArray()
            }
        }
    }

    private fun indexOf(haystack: ByteArray, needle: ByteArray): Int {
        if (needle.isEmpty() || haystack.size < needle.size) return -1
        for (index in 0..haystack.size - needle.size) {
            var matches = true
            for (offset in needle.indices) {
                if (haystack[index + offset] != needle[offset]) {
                    matches = false
                    break
                }
            }
            if (matches) return index
        }
        return -1
    }
}

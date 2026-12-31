package com.example.splitreader.presentation.catalog

import android.app.Activity
import android.app.Application
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import androidx.activity.ComponentActivity
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import com.example.splitreader.domain.model.CatalogBook
import com.example.splitreader.domain.model.CatalogSource
import com.example.splitreader.presentation.theme.SplitReaderTheme
import com.example.splitreader.screenshot.ScreenFixtures
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** The Catalog screen for a source whose books come through the browser, and the browser's intent. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class, qualifiers = "w411dp-h914dp")
class CatalogBrowserBooksTest {

    @get:Rule val composeRule = createAndroidComposeRule<ComponentActivity>()

    private val tapped = mutableListOf<CatalogBook>()

    private fun show(state: CatalogUiState) = composeRule.setContent {
        SplitReaderTheme {
            CatalogScreen(
                uiState = state, driveState = DriveUiState(), onQueryChange = {}, onSourceSelected = {},
                onDownload = { tapped += it }, onRetry = {}, onPickFromDrive = {}, onSignInWithGoogle = {},
            )
        }
    }

    /** What TalkBack says a double tap does: the row and its button both name it. */
    private fun clickLabel(label: String) = SemanticsMatcher("click label is $label") {
        it.config.getOrNull(SemanticsActions.OnClick)?.label == label
    }

    @Test
    fun `Standard Ebooks shows how to get a book, and a button per row by what the library holds`() {
        val owned = ScreenFixtures.standardEbooks.books[1]
        show(ScreenFixtures.standardEbooks.copy(ownedPageBooks = setOf(owned.id)))

        composeRule.onNodeWithText("Download the EPUB in the browser, then add it with Open book.").assertIsDisplayed()
        composeRule.onAllNodesWithText("Get in browser", useUnmergedTree = true).assertCountEquals(1)
        composeRule.onAllNodesWithText("Read", useUnmergedTree = true).assertCountEquals(1)
        composeRule.onAllNodes(clickLabel("Get in browser")).assertCountEquals(2)
        composeRule.onAllNodes(clickLabel("Read")).assertCountEquals(2)

        composeRule.onNodeWithText("Get in browser").performClick()
        assertEquals(listOf(ScreenFixtures.standardEbooks.books[0]), tapped)
    }

    @Test
    fun `the line is Standard Ebooks' own, not the other source's nor Drive's`() {
        show(ScreenFixtures.standardEbooks)
        composeRule.onNodeWithText("Google Drive").performClick()
        composeRule.onNodeWithText(CATALOG_BROWSER_HINT).assertDoesNotExist()
    }

    @Test
    fun `the other source has no line, and its rows are Read`() {
        show(ScreenFixtures.catalogRich)
        composeRule.onNodeWithText(CATALOG_BROWSER_HINT).assertDoesNotExist()
        composeRule.onAllNodesWithText("Get in browser", useUnmergedTree = true).assertCountEquals(0)
    }

    @Test
    fun `the page opens as a view of its address`() {
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()

        assertTrue(openInBrowser(activity, "https://standardebooks.org/ebooks/jane-austen/emma"))

        val intent = shadowOf(activity).nextStartedActivity
        assertEquals(Intent.ACTION_VIEW, intent.action)
        assertEquals("https://standardebooks.org/ebooks/jane-austen/emma", intent.dataString)
        assertEquals(setOf(Intent.CATEGORY_BROWSABLE), intent.categories)
    }

    private fun assertToldWhenStartingThrows(failure: RuntimeException) {
        var asked = 0
        val context = object : ContextWrapper(composeRule.activity) {
            override fun startActivity(intent: Intent?) { asked++; throw failure }
        }
        assertFalse(openInBrowser(context as Context, "https://standardebooks.org/ebooks/jane-austen/emma"))
        assertEquals(1, asked)
    }

    @Test
    fun `a device without a browser is told, not crashed`() = assertToldWhenStartingThrows(ActivityNotFoundException())

    @Test
    fun `an app that does not let itself be started is no browser`() = assertToldWhenStartingThrows(SecurityException())
}

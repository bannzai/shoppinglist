package com.bannzai.shoppinglist

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Looper
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** アプリの同期を挟まずにキャッシュのアイテムの状態だけが変わった時の、ウィジェットの「済み/全体」の件数の表示。 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class ShoppingListWidgetCountTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val preferences: SharedPreferences =
        context.getSharedPreferences("HomeWidgetPreferences", Context.MODE_PRIVATE)

    @Before
    fun setUp() {
        // google-services.json の無い環境でも、未ログインの FirebaseAuth を作れるようにする
        if (FirebaseApp.getApps(context).isEmpty()) {
            FirebaseApp.initializeApp(
                context,
                FirebaseOptions.Builder()
                    .setApplicationId("1:1:android:1")
                    .setApiKey("test")
                    .setProjectId("test")
                    .build()
            )
        }
    }

    /** 表示中のリストのアイテムを保存する。widget_done_count / widget_total_count は、公開済みの版のアプリが端末に残した古い件数を表す。 */
    private fun saveWidgetData(itemsJson: String, totalCount: Int) {
        preferences.edit()
            .putString("widget_current_group_id", "group1")
            .putString("widget_current_shopping_list_id", "list1")
            .putString("widget_items_group1_list1", itemsJson)
            .putInt("widget_done_count_group1_list1", 0)
            .putInt("widget_total_count_group1_list1", totalCount)
            .commit()
    }

    /** statuses の順に item0, item1, ... を持つアイテムの JSON 配列を返す。 */
    private fun itemsJson(statuses: List<String>): String =
        statuses.mapIndexed { index, status -> """{"id":"item$index","message":"品物$index","status":"$status"}""" }
            .joinToString(prefix = "[", postfix = "]")

    private fun placeWidget(): Int =
        shadowOf(AppWidgetManager.getInstance(context))
            .createWidget(ShoppingListWidgetProvider::class.java, R.layout.shopping_list_widget)

    private fun displayedText(widgetID: Int, viewID: Int): String =
        shadowOf(AppWidgetManager.getInstance(context)).getViewFor(widgetID)
            .findViewById<TextView>(viewID).text.toString()

    /** ウィジェットの行のタップで届く broadcast を receiver に渡し、続くウィジェットの更新まで進める。 */
    private fun toggleItem(itemID: String, currentStatus: String) {
        ShoppingListWidgetToggleReceiver().onReceive(
            context,
            Intent(ShoppingListWidgetToggleReceiver.ACTION_TOGGLE_ITEM)
                .putExtra("itemID", itemID)
                .putExtra("currentStatus", currentStatus)
        )
        shadowOf(Looper.getMainLooper()).idle()
    }

    @Test
    fun countFollowsToggleWithoutAppSync() {
        saveWidgetData(itemsJson = itemsJson(listOf("unchecked", "unchecked")), totalCount = 2)
        val widgetID = placeWidget()
        assertEquals("0/2", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item0", currentStatus = "unchecked")
        assertEquals("\u2611", displayedText(widgetID, R.id.item_check_0))
        assertEquals("1/2", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item0", currentStatus = "checked")
        assertEquals("\u2610", displayedText(widgetID, R.id.item_check_0))
        assertEquals("0/2", displayedText(widgetID, R.id.widget_count))
    }

    @Test
    fun countIncludesItemsBeyondDisplayedRows() {
        saveWidgetData(
            itemsJson = itemsJson(listOf("unchecked", "unchecked", "unchecked", "unchecked", "unchecked", "checked", "checked")),
            totalCount = 7
        )
        val widgetID = placeWidget()
        assertEquals("2/7", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item4", currentStatus = "unchecked")
        assertEquals("3/7", displayedText(widgetID, R.id.widget_count))
    }

    @Test
    fun countIsZeroWithoutReadableItems() {
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))

        saveWidgetData(itemsJson = "[]", totalCount = 0)
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))

        saveWidgetData(itemsJson = "not json", totalCount = 0)
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))
    }
}

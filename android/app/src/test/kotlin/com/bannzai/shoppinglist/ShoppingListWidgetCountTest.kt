package com.bannzai.shoppinglist

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Looper
import android.widget.TextView
import androidx.test.core.app.ApplicationProvider
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** アプリの同期を挟まずにキャッシュのアイテムの状態だけが変わった時の、ウィジェットの「済み/全体」の件数の表示。 */
@RunWith(RobolectricTestRunner::class)
// 動作確認に使う emulator の Android 15 (API 35) に合わせる
@Config(sdk = [35])
class ShoppingListWidgetCountTest {
    /** ウィジェットを置くアプリの Context。 */
    private val context: Context = ApplicationProvider.getApplicationContext()

    /** home_widget パッケージがウィジェットのデータを保存する SharedPreferences。 */
    private val preferences: SharedPreferences =
        context.getSharedPreferences("HomeWidgetPreferences", Context.MODE_PRIVATE)

    /** 表示中のリストのアイテムを保存する。widget_done_count / widget_total_count は、公開済みの版のアプリが端末に残した古い件数を表す。 */
    private fun saveWidgetData(itemsJSON: String, totalCount: Int) {
        preferences.edit()
            .putString("widget_current_group_id", "group1")
            .putString("widget_current_shopping_list_id", "list1")
            .putString("widget_items_group1_list1", itemsJSON)
            .putInt("widget_done_count_group1_list1", 0)
            .putInt("widget_total_count_group1_list1", totalCount)
            .commit()
    }

    /** statuses の順に item0, item1, ... を持つアイテムの JSON 配列を返す。 */
    private fun itemsJSON(statuses: List<String>): String =
        statuses.mapIndexed { index, status -> """{"id":"item$index","message":"品物$index","status":"$status"}""" }
            .joinToString(prefix = "[", postfix = "]")

    /** ホーム画面にウィジェットを 1 つ置き、その ID を返す。 */
    private fun placeWidget(): Int =
        shadowOf(AppWidgetManager.getInstance(context))
            .createWidget(ShoppingListWidgetProvider::class.java, R.layout.shopping_list_widget)

    /** 置いたウィジェットの viewID の TextView に出ている文字列を返す。 */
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

    /** 行を押すと、アプリの同期が無くてもチェックと同時に件数が変わる。 */
    @Test
    fun countFollowsToggleWithoutAppSync() {
        saveWidgetData(itemsJSON = itemsJSON(listOf("unchecked", "unchecked")), totalCount = 2)
        val widgetID = placeWidget()
        assertEquals("0/2", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item0", currentStatus = "unchecked")
        assertEquals("\u2611", displayedText(widgetID, R.id.item_check_0))
        assertEquals("1/2", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item0", currentStatus = "checked")
        assertEquals("\u2610", displayedText(widgetID, R.id.item_check_0))
        assertEquals("0/2", displayedText(widgetID, R.id.widget_count))
    }

    /** 件数は、ウィジェットに出ない 6 件目以降も数える。 */
    @Test
    fun countIncludesItemsBeyondDisplayedRows() {
        saveWidgetData(
            itemsJSON = itemsJSON(listOf("unchecked", "unchecked", "unchecked", "unchecked", "unchecked", "checked", "checked")),
            totalCount = 7
        )
        val widgetID = placeWidget()
        assertEquals("2/7", displayedText(widgetID, R.id.widget_count))

        toggleItem(itemID = "item4", currentStatus = "unchecked")
        assertEquals("3/7", displayedText(widgetID, R.id.widget_count))
    }

    /** アイテムが保存されていない・空・JSON として読めない時は 0/0 を出す。 */
    @Test
    fun countIsZeroWithoutReadableItems() {
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))

        saveWidgetData(itemsJSON = "[]", totalCount = 0)
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))

        saveWidgetData(itemsJSON = "not json", totalCount = 0)
        assertEquals("0/0", displayedText(placeWidget(), R.id.widget_count))
    }
}

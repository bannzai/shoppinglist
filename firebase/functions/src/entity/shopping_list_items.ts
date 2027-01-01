import * as z from "zod";

/** 写真・URL から読み取った買い物リストの商品名。何も読み取れなかった時は空配列になる。 */
export const ShoppingListItemsSchema = z.object({
  shoppingListItems: z.array(z.string()),
});

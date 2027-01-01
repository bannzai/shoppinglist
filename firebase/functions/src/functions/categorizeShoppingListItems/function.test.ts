// firebase-admin のモック
const mockCollection = jest.fn();
const mockRunTransaction = jest.fn();
const mockFirestoreInstance = {
  collection: mockCollection,
  runTransaction: mockRunTransaction,
};

const mockServerTimestamp = jest.fn(() => "SERVER_TIMESTAMP");
const mockIncrement = jest.fn((n: number) => `INCREMENT_${n}`);

import {
  IN_MAINTENANCE_WITH_BUTTON_JSON,
  NOT_IN_MAINTENANCE_JSON,
} from "../../lib/maintenance/test/support/fixtures";

jest.mock("firebase-admin", () => ({
  __esModule: true,
  default: {
    firestore: jest.fn(() => mockFirestoreInstance),
    initializeApp: jest.fn(),
  },
}));

jest.mock("firebase-admin/firestore", () => ({
  // zTimestamp (z.instanceof(Timestamp)) 等が実物の Timestamp クラスを必要とするため、
  // モジュール全体を潰さず必要な static だけ差し替える
  ...jest.requireActual("firebase-admin/firestore"),
  FieldValue: {
    serverTimestamp: mockServerTimestamp,
    increment: mockIncrement,
  },
}));

// RevenueCat プレミアム判定のモック
const mockHasPremiumEntitlement = jest.fn();
jest.mock("../utils/premium", () => ({
  hasPremiumEntitlement: (...args: unknown[]) =>
    mockHasPremiumEntitlement(...args),
  revenueCatSecretApiKey: { value: () => "test-rc-secret-key" },
}));

// genkit のモック
const mockCurrentContext = jest.fn();
const mockGenerate = jest.fn();
let capturedFlowFn: (input: {
  itemNames: string[];
  existingCategoryNames: string[];
}) => Promise<any>;

jest.mock("../utils/genkit", () => ({
  ai: {
    defineFlow: (_config: any, fn: any) => {
      capturedFlowFn = fn;
      return fn;
    },
    currentContext: mockCurrentContext,
    generate: (...args: unknown[]) => mockGenerate(...args),
  },
  claudeModelName: "anthropic/claude-haiku-5-5",
  claudeGenerationConfig: { maxOutputTokens: 123 },
  anthropicAPIKey: { name: "ANTHROPIC_API_KEY" },
}));

// メンテナンス中の判定 (firebase-functions/v2/https は同じファイルに解決される) が実物の HttpsError を使うため、
/** onCallGenkit に渡された、Function の公開の設定。 */
let mockCallableOptions: any;

// onCallGenkit だけを差し替える
jest.mock("firebase-functions/https", () => ({
  ...jest.requireActual("firebase-functions/https"),
  onCallGenkit: (options: any, flow: any) => {
    mockCallableOptions = options;
    return flow;
  },
}));

jest.mock("../utils/authPolicy", () => ({
  appAuthPolicy: jest.fn(() => () => true),
}));

const mockLoggerWarn = jest.fn();
jest.mock("firebase-functions", () => ({
  logger: { info: jest.fn(), warn: mockLoggerWarn, error: jest.fn() },
}));

// メンテナンス中の状態の読み手のモック (テストが本物の状態を返す Worker を読まないようにする)
const mockReadMaintenanceState = jest.fn();
jest.mock("../utils/maintenance", () => ({
  readMaintenanceState: (...args: unknown[]) =>
    mockReadMaintenanceState(...args),
}));

require("./function");

/** aiUsageRefのモックを構築するヘルパー。 */
function setupFirestoreMocks(aiUsageRef: any) {
  mockCollection.mockImplementation((path: string) => {
    if (path === "users") {
      return {
        doc: jest.fn(() => ({
          isUserReference: true,
          collection: jest.fn(() => ({
            doc: jest.fn(() => aiUsageRef),
          })),
        })),
      };
    }
    return {};
  });
}

/**
 * トランザクションモックを設定するヘルパー。
 * userExists の既定値は、アカウントを削除していない通常のユーザーを表す true。
 */
function setupTransactionMock(
  aiUsageRef: any,
  aiUsageData: { exists: boolean; data: any },
  userExists = true
) {
  const txGet = jest.fn(async (reference: any) =>
    reference.isUserReference
      ? { exists: userExists }
      : { exists: aiUsageData.exists, data: () => aiUsageData.data }
  );
  const txUpdate = jest.fn();
  const txSet = jest.fn();
  mockRunTransaction.mockImplementation(async (handler: any) =>
    handler({ get: txGet, update: txUpdate, set: txSet })
  );
  setupFirestoreMocks(aiUsageRef);
  return { txGet, txUpdate, txSet };
}

describe("categorizeShoppingListItems", () => {
  test("Claude の API キーの secret を読める設定で公開する", () => {
    expect(mockCallableOptions.secrets).toContainEqual({
      name: "ANTHROPIC_API_KEY",
    });
  });

  beforeEach(() => {
    jest.clearAllMocks();
    // デフォルト: メンテナンス中でない
    mockReadMaintenanceState.mockResolvedValue(NOT_IN_MAINTENANCE_JSON);
    // デフォルト: 無料ユーザー
    mockHasPremiumEntitlement.mockResolvedValue(false);
    // デフォルト: Genkit からの正常レスポンス
    mockGenerate.mockResolvedValue({
      output: {
        categorizedItems: [
          { name: "にんじん", categoryName: "野菜" },
          { name: "牛乳", categoryName: "乳製品" },
        ],
      },
    });
  });

  test("正常系: 既存ドキュメントで categorizeCount がインクリメントされる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const aiUsageRef = { id: "aiUsageRef" };
    const { txUpdate, txSet } = setupTransactionMock(aiUsageRef, {
      exists: true,
      data: { categorizeCount: 2 },
    });

    const result = await capturedFlowFn({
      itemNames: ["にんじん", "牛乳"],
      existingCategoryNames: ["野菜"],
    });

    expect(result.result).toBe("OK");
    expect(result.data.categorizedItems).toEqual([
      { name: "にんじん", categoryName: "野菜" },
      { name: "牛乳", categoryName: "乳製品" },
    ]);
    expect(txUpdate).toHaveBeenCalledWith(
      aiUsageRef,
      expect.objectContaining({ categorizeCount: "INCREMENT_1" })
    );
    expect(txSet).not.toHaveBeenCalled();
    expect(mockGenerate).toHaveBeenCalledWith(
      expect.objectContaining({
        model: "anthropic/claude-haiku-5-5",
        config: { maxOutputTokens: 123 },
        output: { schema: expect.anything() },
      })
    );
  });

  test("正常系: 新規ドキュメントが作成される", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const aiUsageRef = { id: "aiUsageRef" };
    const { txUpdate, txSet } = setupTransactionMock(aiUsageRef, {
      exists: false,
      data: undefined,
    });

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("OK");
    expect(txSet).toHaveBeenCalledWith(
      aiUsageRef,
      expect.objectContaining({
        userID: "user-1",
        categorizeCount: 1,
        imageRecognitionCount: 0,
        urlRecognitionCount: 0,
      })
    );
    expect(txUpdate).not.toHaveBeenCalled();
  });

  test("入力に存在しないアイテム名はフィルタされる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockGenerate.mockResolvedValue({
      output: {
        categorizedItems: [
          { name: "にんじん", categoryName: "野菜" },
          // 入力に無い名前。ハルシネーション対策でフィルタされる
          { name: "存在しない商品", categoryName: "その他" },
        ],
      },
    });
    setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: true, data: { categorizeCount: 0 } }
    );

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("OK");
    expect(result.data.categorizedItems).toEqual([
      { name: "にんじん", categoryName: "野菜" },
    ]);
  });

  test("アカウントを削除して本人の文書が無い時は利用回数の文書を作らず、AI も呼ばない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    const { txUpdate, txSet } = setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: false, data: undefined },
      false
    );

    expect((await capturedFlowFn({
      itemNames: ["牛乳"],
      existingCategoryNames: [],
    })).result).toBe("NG");
    expect(txSet).not.toHaveBeenCalled();
    expect(txUpdate).not.toHaveBeenCalled();
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  test("未認証なら NG を返し generate を呼ばない", async () => {
    mockCurrentContext.mockReturnValue(undefined);

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("NG");
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  test("アイテムが空なら NG を返し generate を呼ばない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const result = await capturedFlowFn({
      itemNames: ["", "   "],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("NG");
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  test("月次上限に達していたら NG を返し generate を呼ばない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    // 無料上限は 5。既に 5 使用済み
    setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: true, data: { categorizeCount: 5 } }
    );

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toContain("月間利用回数");
    expect(mockGenerate).not.toHaveBeenCalled();
    // 上限発動が Cloud Logging で確認できるよう warn ログが出ることを確認 (Issue #524)
    expect(mockLoggerWarn).toHaveBeenCalledWith(
      "categorizeShoppingListItems: monthly limit reached",
      expect.objectContaining({
        uid: "user-1",
        monthlyLimit: 5,
        isPremium: false,
      })
    );
  });

  test("プレミアムユーザーは無料上限(5回)超過後も利用できる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "premium-user" } });
    mockHasPremiumEntitlement.mockResolvedValue(true);
    const { txUpdate } = setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: true, data: { categorizeCount: 5 } }
    );

    const result = await capturedFlowFn({
      itemNames: ["にんじん", "牛乳"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("OK");
    expect(mockHasPremiumEntitlement).toHaveBeenCalledWith("premium-user");
    expect(txUpdate).toHaveBeenCalled();
  });

  test("プレミアムユーザーも月次上限(50回)に達したら NG を返す", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "premium-user" } });
    mockHasPremiumEntitlement.mockResolvedValue(true);
    setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: true, data: { categorizeCount: 50 } }
    );

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toContain("50回");
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  test("モデル出力が不正なら NG を返す", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockGenerate.mockResolvedValue({ output: { invalid: "data" } });
    setupTransactionMock(
      { id: "aiUsageRef" },
      { exists: true, data: { categorizeCount: 0 } }
    );

    const result = await capturedFlowFn({
      itemNames: ["にんじん"],
      existingCategoryNames: [],
    });

    expect(result.result).toBe("NG");
  });

  test("メンテナンス中は unavailable のエラーで断り、Claude を呼ばず利用回数も数えない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockReadMaintenanceState.mockResolvedValue(IN_MAINTENANCE_WITH_BUTTON_JSON);

    await expect(capturedFlowFn({
        itemNames: ["にんじん", "牛乳"],
        existingCategoryNames: ["野菜"],
      })).rejects.toMatchObject({
      code: "unavailable",
      details: { maintenance: IN_MAINTENANCE_WITH_BUTTON_JSON },
    });
    expect(mockGenerate).toHaveBeenCalledTimes(0);
    expect(mockRunTransaction).toHaveBeenCalledTimes(0);
  });

  test("メンテナンスが終わると、Claude を呼ぶ処理に戻る", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockReadMaintenanceState.mockResolvedValueOnce(IN_MAINTENANCE_WITH_BUTTON_JSON);
    await expect(capturedFlowFn({
        itemNames: ["にんじん", "牛乳"],
        existingCategoryNames: ["野菜"],
      })).rejects.toMatchObject({
      code: "unavailable",
    });

    mockReadMaintenanceState.mockResolvedValueOnce(NOT_IN_MAINTENANCE_JSON);
    setupTransactionMock({ id: "aiUsageRef" }, {
      exists: true,
      data: { categorizeCount: 0 },
    });
    const result = await capturedFlowFn({
        itemNames: ["にんじん", "牛乳"],
        existingCategoryNames: ["野菜"],
      });

    expect(result.result).toBe("OK");
    expect(mockGenerate).toHaveBeenCalledTimes(1);
  });
});

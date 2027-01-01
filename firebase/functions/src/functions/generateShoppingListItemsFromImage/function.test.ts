// firebase-admin のモック
const mockCollection = jest.fn();
const mockRunTransaction = jest.fn();
const mockFirestoreInstance = {
  collection: mockCollection,
  runTransaction: mockRunTransaction,
};

const mockServerTimestamp = jest.fn(() => "SERVER_TIMESTAMP");
const mockIncrement = jest.fn((n: number) => `INCREMENT_${n}`);

// Storage のモック（元画像保存の検証用）。file(path) の呼び出しパスと
// save / delete の呼び出しを検証できるように共有モックにする。
const mockFileSave = jest.fn();
const mockFileDelete = jest.fn();
const mockStorageFile = jest.fn(() => ({
  save: mockFileSave,
  delete: mockFileDelete,
}));

import {
  IN_MAINTENANCE_WITH_BUTTON_JSON,
  NOT_IN_MAINTENANCE_JSON,
} from "../../lib/maintenance/test/support/fixtures";

jest.mock("firebase-admin", () => ({
  __esModule: true,
  default: {
    firestore: jest.fn(() => mockFirestoreInstance),
    initializeApp: jest.fn(),
    storage: jest.fn(() => ({
      bucket: jest.fn(() => ({
        file: mockStorageFile,
      })),
    })),
  },
}));

const mockGetDownloadURL = jest.fn();
jest.mock("firebase-admin/storage", () => ({
  getDownloadURL: (...args: unknown[]) => mockGetDownloadURL(...args),
}));

// このファイルは Timestamp クラス(zTimestamp等)を使用しないため、
// jest.requireActual による実モジュール読み込みは行わない。
// 実読み込みすると @grpc/grpc-js の GrpcStatus getter が評価され、
// このNode.jsバージョン環境下でクラッシュするため回避する。
jest.mock("firebase-admin/firestore", () => ({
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
  mimeType: string;
  base64Image: string;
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
  claudeGenerationConfig: {
    maxOutputTokens: 123,
    output_config: { effort: "low" },
  },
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
const mockLoggerError = jest.fn();
jest.mock("firebase-functions", () => ({
  logger: { info: jest.fn(), warn: mockLoggerWarn, error: mockLoggerError },
}));

// メンテナンス中の状態の読み手のモック (テストが本物の状態を返す Worker を読まないようにする)
const mockReadMaintenanceState = jest.fn();
jest.mock("../utils/maintenance", () => ({
  readMaintenanceState: (...args: unknown[]) =>
    mockReadMaintenanceState(...args),
}));

require("./function");

/** JPEG の先頭のバイト列だけを持つ画像データ。 */
const jpegBase64Image = Buffer.from([0xff, 0xd8, 0xff, 0xe0]).toString("base64");

/** aiUsageRefのモックを構築するヘルパー。
 * groupDoc を渡すと groups コレクションのモックも構築する（元画像保存の検証用）。 */
function setupFirestoreMocks(aiUsageRef: any, groupDoc?: any) {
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
    if (path === "groups" && groupDoc) {
      return { doc: jest.fn(() => groupDoc) };
    }
    return {};
  });
}

/** groups/{groupID} 配下（shoppingLists / sourceImages）のモックを構築するヘルパー。 */
function buildGroupDocMock({
  groupData,
  listExists = true,
  sourceImageRef = { id: "source-image-1", set: jest.fn() },
  existingSourceImageDocs = [] as any[],
}: {
  groupData: { memberUserIDs: string[] } | undefined;
  listExists?: boolean;
  sourceImageRef?: { id: string; set: jest.Mock };
  existingSourceImageDocs?: any[];
}) {
  const sourceImagesCollection = {
    doc: jest.fn(() => sourceImageRef),
    orderBy: jest.fn(() => ({
      get: jest.fn().mockResolvedValue({ docs: existingSourceImageDocs }),
    })),
  };
  const shoppingListDoc = {
    get: jest.fn().mockResolvedValue({ exists: listExists }),
    collection: jest.fn((name: string) =>
      name === "sourceImages" ? sourceImagesCollection : {}
    ),
  };
  return {
    get: jest.fn().mockResolvedValue({ data: () => groupData }),
    collection: jest.fn(() => ({ doc: jest.fn(() => shoppingListDoc) })),
  };
}

/** 利用回数チェックを通過させる transaction モックを設定するヘルパー。 */
function setupUsageTransaction() {
  const txGet = jest.fn().mockResolvedValue({
    exists: true,
    data: () => ({ imageRecognitionCount: 0 }),
  });
  mockRunTransaction.mockImplementation(async (handler: any) =>
    handler({ get: txGet, update: jest.fn(), set: jest.fn() })
  );
}

describe("generateShoppingListItemsFromImage", () => {
  test("Claude の API キーの secret を読める設定で公開する", () => {
    expect(mockCallableOptions.secrets).toContainEqual({
      name: "ANTHROPIC_API_KEY",
    });
  });

  beforeEach(() => {
    jest.clearAllMocks();
    // デフォルト: メンテナンス中でない
    mockReadMaintenanceState.mockResolvedValue(NOT_IN_MAINTENANCE_JSON);
    // デフォルト: Claudeから正常レスポンスを返す
    mockGenerate.mockResolvedValue({
      output: { shoppingListItems: ["牛乳", "卵"] },
    });
    // デフォルト: 無料ユーザー
    mockHasPremiumEntitlement.mockResolvedValue(false);
  });

  test("正常系: AI利用回数がインクリメントされる（既存ドキュメント）", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest
      .fn()
      .mockResolvedValue({ exists: true, data: () => ({ imageRecognitionCount: 2 }) });
    const txUpdate = jest.fn();
    const txSet = jest.fn();
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: txUpdate, set: txSet })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("OK");
    expect(result.data.shoppingListItems).toEqual(["牛乳", "卵"]);
    expect(txUpdate).toHaveBeenCalledWith(
      aiUsageRef,
      expect.objectContaining({
        imageRecognitionCount: "INCREMENT_1",
      })
    );
    expect(txSet).not.toHaveBeenCalled();
    expect(mockGenerate).toHaveBeenCalledWith(
      expect.objectContaining({
        model: "anthropic/claude-sonnet-5-6",
        config: {
          maxOutputTokens: 123,
          output_config: {
            effort: "low",
            format: {
              type: "json_schema",
              schema: {
                type: "object",
                properties: {
                  shoppingListItems: {
                    type: "array",
                    items: { type: "string" },
                  },
                },
                required: ["shoppingListItems"],
                additionalProperties: false,
              },
            },
          },
        },
        prompt: [
          expect.objectContaining({ media: expect.anything() }),
          { text: expect.stringContaining("買い物リスト") },
        ],
        output: {
          schema: expect.anything(),
          constrained: false,
          instructions: false,
        },
      })
    );
  });

  test("正常系: AI利用回数が新規作成される（ドキュメント未存在）", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest.fn(async (reference: any) => ({
      exists: reference.isUserReference === true,
      data: () => undefined,
    }));
    const txUpdate = jest.fn();
    const txSet = jest.fn();
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: txUpdate, set: txSet })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("OK");
    expect(txSet).toHaveBeenCalledWith(
      aiUsageRef,
      expect.objectContaining({
        userID: "user-1",
        imageRecognitionCount: 1,
      })
    );
    expect(txUpdate).not.toHaveBeenCalled();
  });

  test("境界: 画像から何も読み取れない時は空配列でOKを返す", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockGenerate.mockResolvedValue({ output: { shoppingListItems: [] } });

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest.fn().mockResolvedValue({
      exists: true,
      data: () => ({ imageRecognitionCount: 0 }),
    });
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: jest.fn(), set: jest.fn() })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("OK");
    expect(result.data.shoppingListItems).toEqual([]);
  });

  test("異常系: アカウントを削除して本人の文書が無い時は利用回数の文書を作らず、AI も呼ばない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    const txUpdate = jest.fn();
    const txSet = jest.fn();
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({
        get: async () => ({ exists: false, data: () => undefined }),
        update: txUpdate,
        set: txSet,
      })
    );
    setupFirestoreMocks({ id: "aiUsageRef" });

    expect((await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    })).result).toBe("NG");
    expect(txSet).not.toHaveBeenCalled();
    expect(txUpdate).not.toHaveBeenCalled();
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  test("異常系: 未認証ユーザーがエラーになる", async () => {
    mockCurrentContext.mockReturnValue(undefined);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe("認証されていません");
  });

  test("異常系: authにuidがない場合エラーになる", async () => {
    mockCurrentContext.mockReturnValue({ auth: {} });

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe("認証されていません");
  });

  test("異常系: AIの出力がスキーマに合わない時 (回答を断った時など) はNGを返す", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockGenerate.mockResolvedValue({ output: null });
    setupUsageTransaction();
    setupFirestoreMocks({ id: "aiUsageRef" });

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe("買い物リストの生成に失敗しました");
  });

  test.each([
    ["JPEG", [0xff, 0xd8, 0xff, 0xe0], "image/jpeg"],
    ["PNG", [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a], "image/png"],
    ["WebP", [...Buffer.from("RIFF\0\0\0\0WEBP", "latin1")], "image/webp"],
  ])(
    "正常系: %s は申告された mimeType ではなく中身の形式で Claude に送る",
    async (_name, bytes, expectedMIMEType) => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();
      setupFirestoreMocks({ id: "aiUsageRef" });
      const base64Image = Buffer.from(bytes).toString("base64");

      const result = await capturedFlowFn({
        mimeType: "image/heic",
        base64Image,
      });

      expect(result.result).toBe("OK");
      expect(mockGenerate.mock.calls[0][0].prompt[0]).toEqual({
        media: {
          url: `data:${expectedMIMEType};base64,${base64Image}`,
          contentType: expectedMIMEType,
        },
      });
    }
  );

  test.each([
    ["HEIC", [0, 0, 0, 0x18, ...Buffer.from("ftypheic", "latin1")]],
    ["PDF", [...Buffer.from("%PDF-1.7", "latin1")]],
    ["JPEG に似た先頭 2 バイトだけの列", [0xff, 0xd8, 0x00, 0xe0]],
    ["PNG に似た MNG", [0x8a, 0x4d, 0x4e, 0x47]],
    [
      "WebP の印が RIFF の後に無いデータ",
      [...Buffer.from("XXXX\0\0\0\0WEBP", "latin1")],
    ],
    ["WebP と同じ RIFF の WAV", [...Buffer.from("RIFF\0\0\0\0WAVE", "latin1")]],
  ])(
    "異常系: 中身が %s の時は利用回数を数えずエラーになる",
    async (_name, bytes) => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: Buffer.from(bytes).toString("base64"),
      });

      expect(result.result).toBe("NG");
      expect(result.error.message).toBe("画像形式がサポートされていません");
      expect(mockRunTransaction).not.toHaveBeenCalled();
      expect(mockGenerate).not.toHaveBeenCalled();
    }
  );

  test.each([
    ["Claude の上限 (base64 で 10MB) ちょうど", 7_500_000, "OK"],
    ["上限を 1 バイト超える", 7_500_001, "NG"],
  ])(
    "境界値: 画像サイズが%s (%i バイト) なら %s",
    async (_name, byteLength, expectedResult) => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();
      setupFirestoreMocks({ id: "aiUsageRef" });
      const imageBytes = Buffer.alloc(byteLength);
      imageBytes.set([0xff, 0xd8, 0xff]);

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: imageBytes.toString("base64"),
      });

      expect(result.result).toBe(expectedResult);
      expect(mockGenerate).toHaveBeenCalledTimes(
        expectedResult === "OK" ? 1 : 0
      );
    }
  );

  test("異常系: 空の画像データでエラーになる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: "",
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe("画像サイズが制限を超えています");
  });

  test("異常系: 無料ユーザーの利用回数上限（5回）到達でエラーになる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockHasPremiumEntitlement.mockResolvedValue(false);

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest.fn().mockResolvedValue({
      exists: true,
      data: () => ({ imageRecognitionCount: 5 }),
    });
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: jest.fn(), set: jest.fn() })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe(
      "画像読み取りの月間利用回数（5回）に達しました"
    );
    // AI呼び出しが実行されていないことを確認
    expect(mockGenerate).not.toHaveBeenCalled();
    // 上限発動が Cloud Logging で確認できるよう warn ログが出ることを確認 (Issue #524)
    expect(mockLoggerWarn).toHaveBeenCalledWith(
      "generateShoppingListItemsFromImage: monthly limit reached",
      expect.objectContaining({
        uid: "user-1",
        monthlyLimit: 5,
        isPremium: false,
      })
    );
  });

  test("正常系: プレミアムユーザーは50回まで利用可能", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "premium-user" } });
    mockHasPremiumEntitlement.mockResolvedValue(true);

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest.fn().mockResolvedValue({
      exists: true,
      data: () => ({ imageRecognitionCount: 10 }),
    });
    const txUpdate = jest.fn();
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: txUpdate, set: jest.fn() })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("OK");
    expect(txUpdate).toHaveBeenCalled();
  });

  test("異常系: プレミアムユーザーの利用回数上限（50回）到達でエラーになる", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "premium-user" } });
    mockHasPremiumEntitlement.mockResolvedValue(true);

    const aiUsageRef = { id: "aiUsageRef" };
    const txGet = jest.fn().mockResolvedValue({
      exists: true,
      data: () => ({ imageRecognitionCount: 50 }),
    });
    mockRunTransaction.mockImplementation(async (handler: any) =>
      handler({ get: txGet, update: jest.fn(), set: jest.fn() })
    );

    setupFirestoreMocks(aiUsageRef);

    const result = await capturedFlowFn({
      mimeType: "image/jpeg",
      base64Image: jpegBase64Image,
    });

    expect(result.result).toBe("NG");
    expect(result.error.message).toBe(
      "画像読み取りの月間利用回数（50回）に達しました"
    );
    expect(mockGenerate).not.toHaveBeenCalled();
  });

  describe("元画像の保存（Issue #530）", () => {
    test("正常系: groupID/shoppingListID 指定で元画像が Storage と Firestore に保存される", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();

      const sourceImageRef = { id: "source-image-1", set: jest.fn() };
      setupFirestoreMocks(
        { id: "aiUsageRef" },
        buildGroupDocMock({
          groupData: { memberUserIDs: ["user-1"] },
          sourceImageRef,
        })
      );

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
        shoppingListID: "sl-1",
      });

      expect(result.result).toBe("OK");
      expect(result.data.shoppingListItems).toEqual(["牛乳", "卵"]);
      const expectedStoragePath =
        "groups/g-1/shoppingLists/sl-1/sourceImages/source-image-1.jpeg";
      expect(mockStorageFile).toHaveBeenCalledWith(expectedStoragePath);
      expect(mockFileSave).toHaveBeenCalledWith(
        Buffer.from(jpegBase64Image, "base64"),
        { metadata: { contentType: "image/jpeg" } }
      );
      // ダウンロードトークン生成のため getDownloadURL が呼ばれること
      expect(mockGetDownloadURL).toHaveBeenCalled();
      expect(sourceImageRef.set).toHaveBeenCalledWith(
        expect.objectContaining({
          id: "source-image-1",
          groupID: "g-1",
          shoppingListID: "sl-1",
          userID: "user-1",
          storagePath: expectedStoragePath,
          serverCreatedDateTime: "SERVER_TIMESTAMP",
          serverUpdatedDateTime: "SERVER_TIMESTAMP",
        })
      );
    });

    test("正常系: 上限5枚を超えた古い元画像がドキュメント・Storage ともに削除される", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();

      // createdDateTime 降順で6件返る（6件目 = 最古が超過分）
      const excessDocDelete = jest.fn();
      const existingSourceImageDocs = Array.from({ length: 6 }, (_, i) => ({
        data: () => ({
          storagePath: `groups/g-1/shoppingLists/sl-1/sourceImages/img-${i}.jpeg`,
        }),
        ref: { delete: i === 5 ? excessDocDelete : jest.fn() },
      }));
      setupFirestoreMocks(
        { id: "aiUsageRef" },
        buildGroupDocMock({
          groupData: { memberUserIDs: ["user-1"] },
          existingSourceImageDocs,
        })
      );

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
        shoppingListID: "sl-1",
      });

      expect(result.result).toBe("OK");
      // 最古の1件だけが削除される
      expect(excessDocDelete).toHaveBeenCalled();
      for (let i = 0; i < 5; i++) {
        expect(existingSourceImageDocs[i].ref.delete).not.toHaveBeenCalled();
      }
      expect(mockStorageFile).toHaveBeenCalledWith(
        "groups/g-1/shoppingLists/sl-1/sourceImages/img-5.jpeg"
      );
      expect(mockFileDelete).toHaveBeenCalledWith({ ignoreNotFound: true });
    });

    test("正常系: 元画像の保存に失敗しても抽出結果は OK で返る", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();

      const sourceImageRef = { id: "source-image-1", set: jest.fn() };
      setupFirestoreMocks(
        { id: "aiUsageRef" },
        buildGroupDocMock({
          groupData: { memberUserIDs: ["user-1"] },
          sourceImageRef,
        })
      );
      mockFileSave.mockRejectedValueOnce(new Error("storage write failed"));

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
        shoppingListID: "sl-1",
      });

      expect(result.result).toBe("OK");
      expect(result.data.shoppingListItems).toEqual(["牛乳", "卵"]);
      expect(sourceImageRef.set).not.toHaveBeenCalled();
      expect(mockLoggerError).toHaveBeenCalledWith(
        "generateShoppingListItemsFromImage: saveSourceImage failed",
        expect.objectContaining({ uid: "user-1", groupID: "g-1" })
      );
    });

    test("異常系: 非メンバーは利用回数を消費せずエラーになる", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

      setupFirestoreMocks(
        { id: "aiUsageRef" },
        buildGroupDocMock({ groupData: { memberUserIDs: ["other-user"] } })
      );

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
        shoppingListID: "sl-1",
      });

      expect(result.result).toBe("NG");
      expect(result.error.message).toBe("グループのメンバーではありません");
      expect(mockRunTransaction).not.toHaveBeenCalled();
      expect(mockGenerate).not.toHaveBeenCalled();
    });

    test("異常系: 対象リストが存在しないと利用回数を消費せずエラーになる", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });

      setupFirestoreMocks(
        { id: "aiUsageRef" },
        buildGroupDocMock({
          groupData: { memberUserIDs: ["user-1"] },
          listExists: false,
        })
      );

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
        shoppingListID: "sl-1",
      });

      expect(result.result).toBe("NG");
      expect(result.error.message).toBe("対象の買い物リストが存在しません");
      expect(mockRunTransaction).not.toHaveBeenCalled();
    });

    test("異常系: groupID のみ指定はエラーになる", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupFirestoreMocks({ id: "aiUsageRef" });

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
        groupID: "g-1",
      });

      expect(result.result).toBe("NG");
      expect(result.error.message).toBe(
        "groupID と shoppingListID は両方指定してください"
      );
      expect(mockRunTransaction).not.toHaveBeenCalled();
    });

    test("正常系: groupID/shoppingListID 未指定なら元画像を保存しない（後方互換）", async () => {
      mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
      setupUsageTransaction();
      setupFirestoreMocks({ id: "aiUsageRef" });

      const result = await capturedFlowFn({
        mimeType: "image/jpeg",
        base64Image: jpegBase64Image,
      });

      expect(result.result).toBe("OK");
      expect(mockFileSave).not.toHaveBeenCalled();
    });
  });

  test("メンテナンス中は unavailable のエラーで断り、Claude を呼ばず利用回数も数えない", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockReadMaintenanceState.mockResolvedValue(IN_MAINTENANCE_WITH_BUTTON_JSON);

    await expect(capturedFlowFn({ mimeType: "image/jpeg", base64Image: jpegBase64Image })).rejects.toMatchObject({
      code: "unavailable",
      details: { maintenance: IN_MAINTENANCE_WITH_BUTTON_JSON },
    });
    expect(mockGenerate).toHaveBeenCalledTimes(0);
    expect(mockRunTransaction).toHaveBeenCalledTimes(0);
  });

  test("メンテナンスが終わると、Claude を呼ぶ処理に戻る", async () => {
    mockCurrentContext.mockReturnValue({ auth: { uid: "user-1" } });
    mockReadMaintenanceState.mockResolvedValueOnce(IN_MAINTENANCE_WITH_BUTTON_JSON);
    await expect(capturedFlowFn({ mimeType: "image/jpeg", base64Image: jpegBase64Image })).rejects.toMatchObject({
      code: "unavailable",
    });

    mockReadMaintenanceState.mockResolvedValueOnce(NOT_IN_MAINTENANCE_JSON);
    setupUsageTransaction();
    setupFirestoreMocks({ id: "aiUsageRef" });
    const result = await capturedFlowFn({ mimeType: "image/jpeg", base64Image: jpegBase64Image });

    expect(result.result).toBe("OK");
    expect(mockGenerate).toHaveBeenCalledTimes(1);
  });
});

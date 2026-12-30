/** Firestore の全文書。キーは文書のパス。削除の後に何が残るかをパスの一覧で確かめる。 */
let mockDocuments: Map<string, any>;
/** 削除・更新を失敗させる文書のパス。null なら失敗させない。 */
let mockFailingPath: string | null = null;
/** 所属するグループを探した直後に 1 回だけ呼ぶ。別の端末の処理が削除の途中に確定することを表す。 */
let mockAfterFirstGroupsQuery: (() => void) | null = null;
/** users/user-1 の文書を消す直前に 1 回だけ呼ぶ。 */
let mockBeforeUserDelete: (() => void) | null = null;
/** recursiveDelete を始める時に残っている文書のパス。 */
let mockPathsAtRecursiveDelete: string[] = [];
const mockDeleteUser = jest.fn();
const mockCurrentContext = jest.fn();

/** パスの文書を消す。mockFailingPath に一致する時は消さずに失敗する。 */
function mockDeleteDocument(path: string) {
  if (path === mockFailingPath) {
    throw new Error("firestore down");
  }
  mockDocuments.delete(path);
}

/** パスの文書に更新のフィールドを書く。メンバーの一覧は、arrayRemove で渡された ID を外す。 */
function mockUpdateDocument(path: string, updateFields: any) {
  mockDocuments.set(path, {
    ...mockDocuments.get(path),
    ...updateFields,
    memberUserIDs: mockDocuments
      .get(path)
      .memberUserIDs.filter(
        (memberUserID: string) =>
          memberUserID !== updateFields.memberUserIDs.mockArrayRemove,
      ),
  });
}

/** パスの文書の参照。親の文書を消してもサブコレクションが残る Firestore の挙動に合わせる。 */
function mockDocumentReference(path: string): any {
  return {
    id: path.split("/").pop(),
    path,
    collection: (name: string) => mockCollectionReference(`${path}/${name}`),
    delete: async () => {
      if (path === "users/user-1") {
        mockBeforeUserDelete?.();
        mockBeforeUserDelete = null;
      }
      mockDeleteDocument(path);
    },
  };
}

/** パスのコレクションの参照。where は array-contains だけを扱う。 */
function mockCollectionReference(path: string): any {
  return {
    doc: (id: string) => mockDocumentReference(`${path}/${id}`),
    where: (field: string, operator: string, value: string) => ({
      get: async () => {
        if (operator !== "array-contains") {
          throw new Error(`unsupported operator: ${operator}`);
        }
        const snapshot = {
          docs: [...mockDocuments.entries()]
            .filter(
              ([documentPath, documentData]) =>
                documentPath.startsWith(`${path}/`) &&
                documentPath.split("/").length === path.split("/").length + 1 &&
                documentData[field]?.includes(value),
            )
            .map(([documentPath]) => ({
              id: documentPath.split("/").pop(),
              ref: mockDocumentReference(documentPath),
            })),
        };
        mockAfterFirstGroupsQuery?.();
        mockAfterFirstGroupsQuery = null;
        return snapshot;
      },
    }),
  };
}

jest.mock("firebase-admin", () => ({
  __esModule: true,
  default: {
    firestore: () => ({
      collection: mockCollectionReference,
      // 書き込みのどれかが失敗する時は、どれも書かない
      runTransaction: async (updateFunction: any) => {
        const writes: { path: string; apply: () => void }[] = [];
        await updateFunction({
          update: ({ path }: any, updateFields: any) =>
            writes.push({
              path,
              apply: () => mockUpdateDocument(path, updateFields),
            }),
          delete: ({ path }: any) =>
            writes.push({ path, apply: () => mockDeleteDocument(path) }),
        });
        if (writes.some(({ path }) => path === mockFailingPath)) {
          throw new Error("firestore down");
        }
        writes.forEach(({ apply }) => apply());
      },
      recursiveDelete: async (reference: any) => {
        mockPathsAtRecursiveDelete = [...mockDocuments.keys()];
        for (const path of [...mockDocuments.keys()]) {
          if (
            path === reference.path ||
            path.startsWith(`${reference.path}/`)
          ) {
            mockDeleteDocument(path);
          }
        }
      },
    }),
    auth: () => ({ deleteUser: mockDeleteUser }),
  },
}));

jest.mock("firebase-admin/firestore", () => ({
  FieldValue: {
    arrayRemove: (value: string) => ({ mockArrayRemove: value }),
    serverTimestamp: () => "server-timestamp",
  },
}));

let capturedFlowFn: (input: Record<string, never>) => Promise<any>;

jest.mock("../utils/genkit", () => ({
  ai: {
    defineFlow: (_config: unknown, fn: any) => {
      capturedFlowFn = fn;
      return fn;
    },
    currentContext: mockCurrentContext,
  },
}));
jest.mock("firebase-functions/https", () => ({
  onCallGenkit: (_opts: any, flow: any) => flow,
}));
jest.mock("firebase-functions", () => ({ logger: { error: jest.fn() } }));

require("./function");

/** アカウントの削除で消える文書。 */
const personalDocumentPaths = [
  "users/user-1",
  "users/user-1/privates/UserPrivate_users_user-1",
  "users/user-1/aiUsage/2026-12",
  "users/user-1/premiumEntitlements/PremiumEntitlement_users_user-1",
  "groups/group-1/userProfiles/GroupUserProfile_groups_group-1_users_user-1",
  "groups/group-2/userProfiles/GroupUserProfile_groups_group-2_users_user-1",
];

/** アカウントの削除の後も残る、他のメンバーの文書と共有のデータ。 */
const remainingDocumentPaths = [
  // user-1 が前方一致するため、パスの区切りまで見ないと巻き込まれる
  "users/user-10",
  "users/user-2",
  "users/user-2/privates/UserPrivate_users_user-2",
  "groups/group-1",
  "groups/group-1/userProfiles/GroupUserProfile_groups_group-1_users_user-2",
  "groups/group-1/shoppingLists/list-1",
  "groups/group-1/shoppingLists/list-1/items/item-1",
  "groups/group-1/userCategoryAxes/axis-1",
  "groups/group-1/userCategoryAxes/axis-1/categories/category-1",
  "groups/group-2",
  "groups/group-3",
  "groups/group-3/userProfiles/GroupUserProfile_groups_group-3_users_user-2",
];

/** グループの文書のパスごとのメンバー。 */
const memberUserIDsByGroupPath: Record<string, string[]> = {
  "groups/group-1": ["user-1", "user-2"],
  "groups/group-2": ["user-1"],
  "groups/group-3": ["user-2"],
};

/** 時刻の判定の基準にする現在時刻 (秒)。 */
const nowSeconds = 1_800_000_000;

/** Google と連携した user-1 の認証の文脈。signedInSecondsAgo は最後のサインインからの秒数。 */
function linkedUserContext({
  signedInSecondsAgo,
}: {
  signedInSecondsAgo: number;
}) {
  return {
    auth: {
      uid: "user-1",
      token: {
        auth_time: nowSeconds - signedInSecondsAgo,
        firebase: {
          identities: { "google.com": ["google-id"] },
          sign_in_provider: "google.com",
        },
      },
    },
  };
}

describe("deleteAccount", () => {
  beforeEach(() => {
    jest.clearAllMocks();
    jest.spyOn(Date, "now").mockReturnValue(nowSeconds * 1000);
    mockDeleteUser.mockReset().mockResolvedValue(undefined);
    mockFailingPath = null;
    mockAfterFirstGroupsQuery = null;
    mockBeforeUserDelete = null;
    mockPathsAtRecursiveDelete = [];
    mockDocuments = new Map(
      [...personalDocumentPaths, ...remainingDocumentPaths].map((path) => [
        path,
        { memberUserIDs: memberUserIDsByGroupPath[path] },
      ]),
    );
    mockCurrentContext.mockReturnValue(
      linkedUserContext({ signedInSecondsAgo: 0 }),
    );
  });

  afterEach(() => {
    jest.restoreAllMocks();
  });

  test("正常系: 本人の文書・非公開の文書・全グループの表示名の文書と認証のユーザーが消え、他のメンバーの文書と共有のデータは残る", async () => {
    expect((await capturedFlowFn({})).result).toBe("OK");
    expect([...mockDocuments.keys()]).toEqual(remainingDocumentPaths);
    expect(mockDeleteUser).toHaveBeenCalledWith("user-1");
  });

  test("正常系: 所属する全グループのメンバーの一覧から本人だけが外れ、所属していないグループは変わらない", async () => {
    expect((await capturedFlowFn({})).result).toBe("OK");
    expect(mockDocuments.get("groups/group-1")).toEqual({
      memberUserIDs: ["user-2"],
      updatedDateTime: "server-timestamp",
      serverUpdatedDateTime: "server-timestamp",
    });
    expect(mockDocuments.get("groups/group-2").memberUserIDs).toEqual([]);
    expect(mockDocuments.get("groups/group-3").memberUserIDs).toEqual([
      "user-2",
    ]);
  });

  test("異常系: グループのメンバーの一覧の更新で失敗すると認証のユーザーと表示名の文書を残し、実行し直すと完了する", async () => {
    mockFailingPath = "groups/group-1";

    expect((await capturedFlowFn({})).result).toBe("NG");
    expect(
      mockDocuments.has(
        "groups/group-1/userProfiles/GroupUserProfile_groups_group-1_users_user-1",
      ),
    ).toBe(true);
    expect(mockDeleteUser).not.toHaveBeenCalled();

    mockFailingPath = null;

    expect((await capturedFlowFn({})).result).toBe("OK");
    expect([...mockDocuments.keys()]).toEqual(remainingDocumentPaths);
    expect(mockDocuments.get("groups/group-1").memberUserIDs).toEqual([
      "user-2",
    ]);
  });

  test.each([
    {
      timing: "所属するグループを探した直後",
      setJoin: (join: () => void) => {
        mockAfterFirstGroupsQuery = join;
      },
    },
    {
      timing: "users の文書を消す直前",
      setJoin: (join: () => void) => {
        mockBeforeUserDelete = join;
      },
    },
  ])(
    "正常系: 削除の途中 ($timing) に別の端末から招待を受け入れても、本人はそのグループのメンバーの一覧にも表示名の文書にも残らない",
    async ({ setJoin }) => {
      setJoin(() => {
        mockDocuments.set("groups/group-3", {
          memberUserIDs: ["user-2", "user-1"],
        });
        mockDocuments.set(
          "groups/group-3/userProfiles/GroupUserProfile_groups_group-3_users_user-1",
          {},
        );
      });

      expect((await capturedFlowFn({})).result).toBe("OK");
      expect(mockDocuments.get("groups/group-3").memberUserIDs).toEqual([
        "user-2",
      ]);
      expect([...mockDocuments.keys()]).toEqual(remainingDocumentPaths);
    },
  );

  test("正常系: 他の処理が本人の文書の有無で書き込みを止められるよう、サブコレクションを探す前に users の文書を消す", async () => {
    expect((await capturedFlowFn({})).result).toBe("OK");
    expect(mockPathsAtRecursiveDelete).toContain("users/user-2");
    expect(mockPathsAtRecursiveDelete).not.toContain("users/user-1");
  });

  test("正常系: どのグループにも所属していなくても本人の文書が消える", async () => {
    mockDocuments = new Map([
      ["users/user-1", {}],
      ["users/user-1/privates/UserPrivate_users_user-1", {}],
    ]);

    expect((await capturedFlowFn({})).result).toBe("OK");
    expect(mockDocuments.size).toBe(0);
    expect(mockDeleteUser).toHaveBeenCalledWith("user-1");
  });

  test.each(personalDocumentPaths)(
    "異常系: %s の削除で失敗すると認証のユーザーを残し、実行し直すと完了する",
    async (failingPath) => {
      mockFailingPath = failingPath;

      expect(await capturedFlowFn({})).toEqual({
        result: "NG",
        error: { message: "アカウントの削除に失敗しました" },
      });
      expect(mockDocuments.has(failingPath)).toBe(true);
      expect(mockDeleteUser).not.toHaveBeenCalled();

      mockFailingPath = null;

      expect((await capturedFlowFn({})).result).toBe("OK");
      expect([...mockDocuments.keys()]).toEqual(remainingDocumentPaths);
      expect(mockDeleteUser).toHaveBeenCalledTimes(1);
    },
  );

  test("異常系: 認証のユーザーの削除で失敗しても、実行し直すと完了する", async () => {
    mockDeleteUser.mockRejectedValueOnce(new Error("auth down"));

    expect((await capturedFlowFn({})).result).toBe("NG");
    expect((await capturedFlowFn({})).result).toBe("OK");
    expect(mockDeleteUser).toHaveBeenCalledTimes(2);
  });

  test("冪等: 認証のユーザーが既に消えていても OK を返す", async () => {
    mockDeleteUser.mockRejectedValue(
      Object.assign(new Error("no user"), { code: "auth/user-not-found" }),
    );

    expect((await capturedFlowFn({})).result).toBe("OK");
  });

  test("異常系: 未認証の時は何も消さない", async () => {
    mockCurrentContext.mockReturnValue({});

    expect(await capturedFlowFn({})).toEqual({
      result: "NG",
      error: { message: "認証されていません" },
    });
    expect(mockDocuments.size).toBe(
      personalDocumentPaths.length + remainingDocumentPaths.length,
    );
    expect(mockDeleteUser).not.toHaveBeenCalled();
  });

  test("境界値: 連携したアカウントは最後のサインインから 5 分ちょうどなら削除できる", async () => {
    mockCurrentContext.mockReturnValue(
      linkedUserContext({ signedInSecondsAgo: 300 }),
    );

    expect((await capturedFlowFn({})).result).toBe("OK");
  });

  test("境界値: 連携したアカウントは最後のサインインから 5 分を過ぎると 401 を返し、何も消さない", async () => {
    mockCurrentContext.mockReturnValue(
      linkedUserContext({ signedInSecondsAgo: 301 }),
    );

    const result = await capturedFlowFn({});

    expect(result.result).toBe("NG");
    expect(result.statusCode).toBe(401);
    expect(mockDocuments.size).toBe(
      personalDocumentPaths.length + remainingDocumentPaths.length,
    );
    expect(mockDeleteUser).not.toHaveBeenCalled();
  });

  test("正常系: 再ログインする手段の無いゲストは、サインインから時間が経っていても削除できる", async () => {
    mockCurrentContext.mockReturnValue({
      auth: {
        uid: "user-1",
        token: {
          auth_time: nowSeconds - 86_400,
          firebase: { identities: {}, sign_in_provider: "anonymous" },
        },
      },
    });

    expect((await capturedFlowFn({})).result).toBe("OK");
    expect([...mockDocuments.keys()]).toEqual(remainingDocumentPaths);
  });
});

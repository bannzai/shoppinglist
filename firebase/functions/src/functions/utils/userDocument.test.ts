const mockDoc = jest.fn((id: string) => ({ id }));
jest.mock("firebase-admin", () => ({
  __esModule: true,
  default: { firestore: () => ({ collection: () => ({ doc: mockDoc }) }) },
}));

import { userDocumentExists } from "./userDocument";

/** 本人の users の文書の有無を返すトランザクションで userDocumentExists を呼ぶ。 */
async function callWithUserDocument({ exists }: { exists: boolean }) {
  const get = jest.fn(async () => ({ exists }));
  return {
    result: await userDocumentExists({
      transaction: { get } as unknown as FirebaseFirestore.Transaction,
      userID: "user-1",
    }),
    get,
  };
}

describe("userDocumentExists", () => {
  const originalGenkitEnv = process.env.GENKIT_ENV;

  beforeEach(() => {
    delete process.env.GENKIT_ENV;
  });

  afterAll(() => {
    if (originalGenkitEnv === undefined) {
      delete process.env.GENKIT_ENV;
    } else {
      process.env.GENKIT_ENV = originalGenkitEnv;
    }
  });

  test.each([true, false])(
    "トランザクションで読んだ本人の文書の有無 (%s) を返す",
    async (exists) => {
      const { result, get } = await callWithUserDocument({ exists });

      expect(result).toBe(exists);
      expect(get).toHaveBeenCalledWith({ id: "user-1" });
    }
  );

  test("検証用の Dev Server (GENKIT_ENV=dev) では、文書を読まずにあるものとして扱う", async () => {
    process.env.GENKIT_ENV = "dev";

    const { result, get } = await callWithUserDocument({ exists: false });

    expect(result).toBe(true);
    expect(get).not.toHaveBeenCalled();
  });
});

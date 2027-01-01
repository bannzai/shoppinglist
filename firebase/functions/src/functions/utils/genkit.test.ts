describe("utils/genkit", () => {
  const originalAPIKey = process.env.ANTHROPIC_API_KEY;

  beforeEach(() => {
    jest.resetModules();
  });

  afterEach(() => {
    if (originalAPIKey === undefined) {
      delete process.env.ANTHROPIC_API_KEY;
    } else {
      process.env.ANTHROPIC_API_KEY = originalAPIKey;
    }
  });

  // secrets に ANTHROPIC_API_KEY を指定していない Functions とデプロイ時の解析でも、
  // index.ts からこのファイルが読み込まれる。
  test.each([undefined, ""])(
    "ANTHROPIC_API_KEY が %p でも読み込みで例外にならない",
    (apiKey) => {
      if (apiKey === undefined) {
        delete process.env.ANTHROPIC_API_KEY;
      } else {
        process.env.ANTHROPIC_API_KEY = apiKey;
      }

      expect(() => require("./genkit")).not.toThrow();
    }
  );

  test("既定のモデルがプラグインの構造化出力に対応するモデルとして登録されている", async () => {
    process.env.ANTHROPIC_API_KEY = "test-api-key";
    const { ai, claudeModelName } = require("./genkit");

    const action = await ai.registry.lookupAction(`/model/${claudeModelName}`);

    expect(action.__action.metadata.model.supports.constrained).toBe("all");
  });
});

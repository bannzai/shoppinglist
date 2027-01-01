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

    expect(
      (await ai.registry.lookupAction(`/model/${claudeModelName}`)).__action
        .metadata.model.supports.constrained
    ).toBe("all");
  });

  test("生成の設定が Claude API への依頼に載る", async () => {
    process.env.ANTHROPIC_API_KEY = "test-api-key";
    const fetchMock = jest.spyOn(globalThis, "fetch").mockResolvedValue(
      new Response(
        JSON.stringify({
          id: "msg_1",
          type: "message",
          role: "assistant",
          model: "claude-haiku-5-5",
          content: [{ type: "text", text: "ok" }],
          stop_reason: "end_turn",
          stop_sequence: null,
          usage: { input_tokens: 1, output_tokens: 1 },
        }),
        { headers: { "content-type": "application/json" } }
      )
    );
    const { ai, claudeModelName, claudeGenerationConfig } = require("./genkit");

    await ai.generate({
      model: claudeModelName,
      config: claudeGenerationConfig,
      prompt: "test",
    });

    expect(
      JSON.parse(fetchMock.mock.calls[0][1]?.body as string)
    ).toMatchObject({
      model: "claude-haiku-5-5",
      max_tokens: 16000,
      output_config: { effort: "low" },
    });
    fetchMock.mockRestore();
  });
});

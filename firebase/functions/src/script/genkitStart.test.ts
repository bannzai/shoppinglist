import { execFileSync } from "node:child_process";
import { join } from "node:path";

import { scripts } from "../../package.json";

describe("npm run genkit:start", () => {
  it("起動するコマンドが、グローバルインストールに頼らず node_modules から実行できる", () => {
    expect(
      execFileSync(
        join(__dirname, "../../node_modules/.bin", scripts["genkit:start"].split(" -- ")[1].split(" ")[0]),
        ["--version"],
        { encoding: "utf8" }
      )
    ).toMatch(/^tsx v\d+\./);
  });
});

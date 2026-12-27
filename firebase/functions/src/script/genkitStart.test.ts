import { execFileSync } from "node:child_process";
import { join } from "node:path";

import { scripts } from "../../package.json";

const functionsDirectory = join(__dirname, "../..");

describe("npm run genkit:start", () => {
  it("起動するコマンドが、グローバルインストールに頼らず node_modules から実行できる", () => {
    const command = scripts["genkit:start"].split(" -- ")[1].split(" ")[0];

    const output = execFileSync(join(functionsDirectory, "node_modules/.bin", command), ["--version"], {
      encoding: "utf8",
    });

    expect(output).toMatch(/^tsx v\d+\./);
  });
});

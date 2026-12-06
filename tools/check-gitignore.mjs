// Fail when a file is both tracked and matched by .gitignore. Git will keep
// serving an ignored file from the index until it is removed explicitly, so a
// clean `git status` is not enough to catch this.
//
// Run with: bun tools/check-gitignore.mjs

import { execFileSync } from "node:child_process";

function trackedIgnoredFiles() {
  // Anchor to the repository root so running this from tools/ (or any other
  // subdirectory) cannot make `git ls-files` silently check only that subtree.
  const root = execFileSync("git", ["rev-parse", "--show-toplevel"], {
    encoding: "utf8",
  }).trim();
  const output = execFileSync(
    "git",
    ["-C", root, "ls-files", "-ci", "--exclude-standard", "-z"],
    { encoding: "utf8" },
  );
  return output.split("\0").filter(Boolean).sort();
}

let files;
try {
  files = trackedIgnoredFiles();
} catch (error) {
  console.error(`FAIL  could not inspect tracked files: ${error.message}`);
  process.exit(1);
}

if (files.length === 0) {
  console.log("PASS  no tracked files match .gitignore");
  process.exit(0);
}

console.error("FAIL  these tracked files match .gitignore:");
for (const file of files) console.error(`  ${file}`);
console.error("Remove them from the index with `git rm --cached <path>` or fix .gitignore.");
process.exit(1);

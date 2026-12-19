// Checks that the workflows and the shared steps of a repository read only the GitHub values that an organization whose appKeySource is
// secret-fetch-step still keeps in GitHub (blueprint-shared.secrets.ci-fetch githubValues). No dependency.
//
//   vars     Only a control value of the workflow may be a repository variable: the values read in runs-on, in the if: of a job or in
//            strategy and matrix, before any value is fetched (ALLOWED_VARS). Blueprint's own CI runs the same list through the
//            config-variables of actionlint (actionlint.secret-fetch.yaml), and a test compares the two lists.
//   secrets  The only secret a workflow reads is GITHUB_TOKEN (ALLOWED_SECRETS). Every other value, the private key of the App
//            included, comes from the fetch step.
//
// A repository that has a workflow of its own may list the extra names in .github/secret-fetch-whitelist.json:
//   { "vars": [{ "name": "<NAME>", "reason": "<why>" }], "secrets": [{ "name": "<NAME>", "reason": "<why>" }] }
// Every entry needs a reason, and an entry without one is a problem.
// Only text inside ${{ }} is read, and a line that is only a comment is skipped.
//
// usage: node scripts/ci/check-secret-whitelist.mjs [--no-vars] [--no-secrets] [<repository root>...]     default: .
// Exit status: 0 every value is on the list, 1 a value is not, 2 wrong arguments.
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export const ALLOWED_VARS = ["DEPLOY_ENABLED", "ISSUES_ENABLED", "LINUX_RUNNER", "LINUX_VM_RUNNER", "PUBLISH_ENABLED"];
export const ALLOWED_SECRETS = ["GITHUB_TOKEN"];
export const EXTRA_FILE = ".github/secret-fetch-whitelist.json";

// The values a text reads from the vars and secrets contexts: [{ kind, name, line }]. A bracket form (vars['X'], secrets[x]) has name null,
// since the name is not in the text.
export function contextReads(text) {
  const cleaned = text.split("\n").map((l) => (/^\s*#/.test(l) ? "" : l)).join("\n");
  const reads = [];
  for (const m of cleaned.matchAll(/\$\{\{([\s\S]*?)\}\}/g)) {
    const first = cleaned.slice(0, m.index).split("\n").length;
    for (const r of m[1].matchAll(/\b(vars|secrets)\s*(?:\.\s*([A-Za-z_][\w-]*)|\[)/g)) {
      const line = first + m[1].slice(0, r.index).split("\n").length - 1;
      reads.push({ kind: r[1], name: r[2] ?? null, line });
    }
  }
  return reads;
}

// The problems of one file: [{ file, line, message }]. extra is { vars: [name], secrets: [name] }.
export function fileProblems(file, text, { vars = true, secrets = true, extra = { vars: [], secrets: [] } } = {}) {
  const out = [];
  for (const r of contextReads(text)) {
    if (r.kind === "vars" && !vars) continue;
    if (r.kind === "secrets" && !secrets) continue;
    const allowed = r.kind === "vars" ? [...ALLOWED_VARS, ...extra.vars] : [...ALLOWED_SECRETS, ...extra.secrets];
    if (r.name === null) out.push({ file, line: r.line, message: `${r.kind}[...] hides the name, so it cannot be checked: write ${r.kind}.<NAME>` });
    else if (!allowed.includes(r.name)) {
      const how = r.kind === "vars" ? "a control value read in runs-on, if: of a job or strategy, which are the only places GitHub cannot give a fetched value" : "GITHUB_TOKEN only";
      out.push({ file, line: r.line, message: `${r.kind}.${r.name} is not on the list of an organization whose appKeySource is secret-fetch-step (${how}); get it from the fetch step` });
    }
  }
  return out;
}

const filesOf = (root) => {
  const out = [];
  const wf = join(root, ".github/workflows");
  if (existsSync(wf)) for (const n of readdirSync(wf).toSorted()) if (/\.ya?ml$/.test(n)) out.push(join(".github/workflows", n));
  const ac = join(root, ".github/actions");
  if (existsSync(ac)) for (const n of readdirSync(ac).toSorted()) for (const f of ["action.yml", "action.yaml"]) if (existsSync(join(ac, n, f))) out.push(join(".github/actions", n, f));
  return out;
};

// The extra names a repository lists, and the problems of the list itself.
export function extraOf(root) {
  const extra = { vars: [], secrets: [] };
  const problems = [];
  const path = join(root, EXTRA_FILE);
  if (!existsSync(path)) return { extra, problems };
  let data;
  try {
    data = JSON.parse(readFileSync(path, "utf8"));
  } catch (e) {
    return { extra, problems: [{ file: EXTRA_FILE, line: 1, message: `not JSON (${e.message})` }] };
  }
  for (const kind of ["vars", "secrets"]) {
    for (const entry of data[kind] ?? []) {
      if (typeof entry?.name !== "string" || typeof entry?.reason !== "string" || entry.reason.trim() === "") problems.push({ file: EXTRA_FILE, line: 1, message: `an entry of ${kind} needs a name and a reason` });
      else extra[kind].push(entry.name);
    }
  }
  return { extra, problems };
}

export function rootProblems(root, options = {}) {
  const { extra, problems } = extraOf(root);
  for (const file of filesOf(root)) problems.push(...fileProblems(file, readFileSync(join(root, file), "utf8"), { ...options, extra }));
  return problems;
}

function main(argv) {
  const options = { vars: true, secrets: true };
  const roots = [];
  for (const a of argv) {
    if (a === "--no-vars") options.vars = false;
    else if (a === "--no-secrets") options.secrets = false;
    else if (a.startsWith("--")) {
      console.error(`unknown option ${a}`);
      return 2;
    } else roots.push(a);
  }
  if (roots.length === 0) roots.push(".");
  let bad = 0;
  for (const root of roots) {
    const problems = rootProblems(root, options);
    for (const p of problems) console.error(`✗ ${join(root, p.file)}:${p.line}: ${p.message}`);
    bad += problems.length;
  }
  if (bad > 0) return 1;
  console.log(`✓ ${roots.length} repository root(s): every vars and secrets value is on the list`);
  return 0;
}

if (process.argv[1] === fileURLToPath(import.meta.url)) process.exit(main(process.argv.slice(2)));

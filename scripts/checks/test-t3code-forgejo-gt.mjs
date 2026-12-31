// Contract test for T3 Code's Forgejo pull request lookups through gt.
//
// T3 asks gt for its accounts and each account's SSH host, matches them
// against the repository remote and sends API requests through gt. This test
// runs T3's own matching, taken from the packaged server program, against the
// answers of this repository's gt, and checks that T3 still makes the calls
// that gt supports. When T3 rewrites this code the test fails: re-check
// modules/home-manager/programs/tea against the new behaviour and update both.
//
// Usage: node test-t3code-forgejo-gt.mjs T3_PACKAGE GT URL SSH_HOST
// T3_PACKAGE is the T3 package or an AI stack bundle that contains it.
import { execFileSync } from "node:child_process";
import fs from "node:fs";
import path from "node:path";
import vm from "node:vm";

const [t3Package, gt, instanceUrl, sshHost] = process.argv.slice(2);
if (!sshHost) {
  console.error("Usage: test-t3code-forgejo-gt.mjs T3_PACKAGE GT URL SSH_HOST");
  process.exit(2);
}

function fail(message) {
  console.error(`FAIL: ${message}`);
  console.error("T3's Forgejo handling and the managed gt no longer fit; see modules/home-manager/programs/tea.");
  process.exit(1);
}

// The program holds its minified script as text. Upstream keeps these names.
const program = fs.readFileSync(path.join(t3Package, "libexec/t3code/server/t3"));
function extract(name) {
  const declaration = `function ${name}(`;
  const start = program.indexOf(declaration);
  if (start < 0 || program.indexOf(declaration, start + 1) >= 0) fail(`expected exactly one \`${declaration}\``);
  // The shortest text that parses is the whole declaration.
  const text = program.toString("utf8", start, start + 20000);
  for (let end = text.indexOf("}"); end >= 0; end = text.indexOf("}", end + 1)) {
    const candidate = text.slice(0, end + 1);
    try {
      new vm.Script(candidate);
      return candidate;
    } catch {
      // Not complete yet.
    }
  }
  fail(`could not parse \`${declaration}\``);
}

// The calls gt answers. T3's own names in them are minified away. It names no
// user as long as gt gives none, which the last one shows.
for (const call of [
  "=`host,user,active`,",
  "args:[`auth`,`status`,`--json`,",
  "authArgs:[`auth`,`status`,`--verify`,`--json`,",
  "args:[`config`,`get`,`ssh_host`,`--host`,",
  "args:[`config`,`get`,`default_host`]",
  "args:[`api`,`--include`,",
  "`--method`,",
  ":[`--input`,`-`],",
  "=>[`--host`,e.baseUrl,...e.login?[`--user`,e.login]:[]]",
]) {
  if (!program.includes(call)) fail(`T3 no longer calls gt with \`${call}\``);
}

const ask = (...args) => execFileSync(gt, args, { encoding: "utf8" });
const accounts = JSON.parse(ask("auth", "status", "--json", "host,user,active"));
// As T3 turns accounts into logins.
const logins = accounts.map(({ host, user, active }) => {
  if (typeof host !== "string" || typeof user !== "string" || typeof active !== "boolean") {
    fail("gt's accounts do not have the types T3 requires");
  }
  return { name: user, url: host, user, default: String(active), ssh_host: ask("config", "get", "ssh_host", "--host", host).trim() };
});

// T3 passes URLs through a helper from another module, which matters only for
// unusual URLs. Its minified name changes with every build.
const parseSource = extract("parseForgejoRemote");
const helper = /new URL\(([\w$]+)\(/.exec(parseSource)?.[1];
if (!helper) fail("parseForgejoRemote no longer passes URLs through one helper");
const context = vm.createContext({ URL, [helper]: (url) => url });
vm.runInContext(
  `${parseSource}\n${extract("matchForgejoLogin")}\n` +
    "globalThis.parse = parseForgejoRemote; globalThis.match = matchForgejoLogin;",
  context,
);
const { parse, match } = context;
const urlHost = new URL(instanceUrl).host;

// As T3 calls it: SSH remotes also pass the host of the requested PR, if any.
function matched(remoteUrl, requestedHost) {
  const remote = parse(remoteUrl);
  if (!remote) fail(`T3 cannot parse the remote ${remoteUrl}`);
  return match(logins, remote, remote.ssh ? requestedHost : undefined, false)?.url;
}

const cases = [
  [`git@${sshHost}:owner/repo.git`, undefined],
  [`git@${sshHost}:owner/repo.git`, urlHost],
  [`ssh://git@${sshHost}/owner/repo.git`, undefined],
  [`${instanceUrl}/owner/repo.git`, undefined],
];
for (const [remoteUrl, requestedHost] of cases) {
  const url = matched(remoteUrl, requestedHost);
  if (url !== instanceUrl) {
    fail(`remote ${remoteUrl} (PR host ${requestedHost ?? "none"}) matched ${url ?? "nothing"}, not ${instanceUrl}`);
  }
}
// The matching is not vacuous: another instance's remote finds nothing.
if (matched("git@other.example:owner/repo.git", undefined) !== undefined) {
  fail("a remote on another host matched the managed instance");
}

console.log(`T3 Code Forgejo contract: ok (${cases.length} remotes match ${instanceUrl})`);

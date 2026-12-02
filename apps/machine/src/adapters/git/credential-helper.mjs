// The git credential helper: asks the machine, over its socket, for the account of the repository git is about to reach (`credential.useHttpPath` makes git name it).
// Plain JavaScript with no imports of the machine's, since git starts it once per request. A refusal stops git (`quit`): no other helper is asked instead.
import { connect } from "node:net";

const socket = process.env.LUNA_GIT_CREDENTIAL_SOCKET;
// Nothing is stored or erased: the machine's store keeps the secrets. With no machine above this git, it has nothing to say.
if (process.argv[2] !== "get" || !socket) process.exit(0);

const quit = (why) => {
  process.stderr.write(`luna: ${String(why).replace(/\s+/g, " ").slice(0, 300)}\n`);
  process.stdout.write("quit=1\n");
  process.exit(0);
};

let input = "";
for await (const chunk of process.stdin) input += chunk;
const asked = Object.fromEntries(
  input.split("\n").flatMap((line) => {
    const at = line.indexOf("=");
    return at > 0 ? [[line.slice(0, at), line.slice(at + 1)]] : [];
  }),
);

const client = connect(socket);
client.setTimeout(15_000, () => quit("the machine does not answer git's request for a credential"));
client.on("error", () => quit("the machine does not answer git's request for a credential"));
client.on("connect", () => client.write(`${JSON.stringify({ protocol: asked.protocol ?? "", host: asked.host ?? "", path: asked.path ?? "" })}\n`));
let answer = "";
client.on("data", (chunk) => (answer += chunk));
client.on("end", () => {
  let said;
  try {
    said = JSON.parse(answer);
  } catch {
    return quit("the machine does not answer git's request for a credential");
  }
  if (said.quit) return quit(said.quit);
  if (said.username && said.password) process.stdout.write(`username=${said.username}\npassword=${said.password}\n`);
  process.exit(0);
});

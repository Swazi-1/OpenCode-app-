// Makes App/Mascot/*.json from the website's own mascot, so both look and move the same.
// node ci/mascot.cjs <the website's claude-look plugin file>
const fs = require("fs"), path = require("path"), out = path.join(__dirname, "../App/Mascot");
const stub = new Proxy(function () {}, { get: (t, k) => (k === Symbol.toPrimitive ? () => "" : stub), apply: () => stub });
const { ACTIONS, OUTFITS, boxesFor } = new Function("require", "module", fs.readFileSync(process.argv[2], "utf8") + "\n;return { ACTIONS, OUTFITS, boxesFor }")(() => stub, { exports: {} });

// Every pose once. The first one is how he stands.
const poses = [{}], ids = { "{}": 0 };
const id = (pose) => ids[JSON.stringify(pose)] ?? ((ids[JSON.stringify(pose)] = poses.length), poses.push(pose) - 1);
const list = (steps) => steps && steps.map(({ hold = 1, ...pose }) => [id(pose), hold]);
const actions = Object.entries(ACTIONS).map(([name, a]) => ({
  id: name, title: a.title, about: a.about, rest: a.rest, pace: a.ms || 150, idle: a.idle ? id(a.idle) : 0,
  steps: list(a.steps), loop: list(a.loop), alone: list(a.alone),
}));
fs.writeFileSync(path.join(out, "mascot-actions.json"), JSON.stringify(actions));

// Each picture is a flat list: colour, left, top, width, height of one block after the other.
for (const outfit of Object.keys(OUTFITS)) for (const snowman of [true, false]) {
  const pictures = poses.map((pose) => boxesFor(pose, { buddy: true, snowman, outfit }).flatMap((b) => [parseInt(b.color.slice(1), 16), b.left, b.top, b.w, b.h]));
  fs.writeFileSync(path.join(out, `mascot-${outfit}-${snowman ? "snowman" : "alone"}.json`), JSON.stringify(pictures));
}
console.log(poses.length, "poses,", actions.length, "actions");

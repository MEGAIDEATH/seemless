/// The page a computer's browser shows for "Receive from Computer". One file, nothing loaded from elsewhere.
enum ReceiverPage {
    static let html = #"""
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Send music to Seemless</title>
<link rel="icon" href="data:,">
<style>
:root { color-scheme: dark; --bg: #0e0f13; --card: #191b22; --line: #343845; --text: #f3f4f7; --soft: #a9afbd; --accent: #9d8cff; --good: #6fd6a0; --bad: #ff9a8f; }
* { box-sizing: border-box; }
body { margin: 0; background: var(--bg); color: var(--text); font: 16px/1.5 system-ui, "Segoe UI", sans-serif; }
main { max-width: 640px; margin: 0 auto; padding: 48px 20px; }
h1 { font-size: 28px; line-height: 1.2; margin: 0 0 8px; }
p { margin: 0 0 16px; color: var(--soft); }
[hidden] { display: none !important; }
label { display: block; font-weight: 600; margin-bottom: 8px; }
.row { display: flex; gap: 12px; flex-wrap: wrap; }
input[type=text] { width: 180px; height: 52px; padding: 0 14px; font: 600 24px/1 ui-monospace, Consolas, monospace; letter-spacing: 4px; color: var(--text); background: var(--card); border: 1px solid var(--line); border-radius: 10px; }
button { min-height: 44px; padding: 0 20px; font-family: inherit; font-size: 16px; font-weight: 600; color: #14101f; background: var(--accent); border: 0; border-radius: 10px; cursor: pointer; }
button.plain { color: var(--text); background: transparent; border: 1px solid var(--line); }
form button { height: 52px; }
:focus-visible { outline: 3px solid var(--accent); outline-offset: 2px; }
#drop { padding: 44px 20px; text-align: center; border: 2px dashed var(--line); border-radius: 16px; background: var(--card); }
#drop.over { border-color: var(--accent); }
#drop strong { display: block; font-size: 20px; margin-bottom: 4px; }
#drop .row { justify-content: center; }
#error { color: var(--bad); margin-top: 12px; min-height: 24px; }
ul { list-style: none; margin: 24px 0 0; padding: 0; }
li { padding: 14px 0; border-bottom: 1px solid var(--line); }
li .name { font-weight: 600; overflow-wrap: anywhere; }
li .state { color: var(--soft); font-size: 15px; overflow-wrap: anywhere; }
li.done .state { color: var(--good); } li.failed .state { color: var(--bad); }
li button { margin-top: 8px; }
progress { width: 100%; height: 6px; margin-top: 8px; accent-color: var(--accent); }
</style>
</head>
<body>
<main>
<h1>Send music to Seemless</h1>
<section id="enter">
  <p>Type the 6 digits shown on your iPhone.</p>
  <form id="form">
    <label for="code">Code</label>
    <div class="row">
      <input id="code" type="text" inputmode="numeric" autocomplete="off" maxlength="7" autofocus>
      <button>Connect</button>
    </div>
  </form>
  <div id="error" role="alert"></div>
</section>
<section id="send" hidden>
  <p>Keep Seemless open on your iPhone until everything is done.</p>
  <div id="drop">
    <strong>Drop a ZIP with songs here</strong>
    <p>Songs and whole folders work too.</p>
    <div class="row">
      <button id="choose" type="button">Choose Files</button>
    </div>
    <input id="files" type="file" multiple hidden accept=".zip,.mp3,.m4a,.flac,.wav,.wave,.aif,.aiff,.aifc,.aac,.adts,.ogg,.oga,.alac,.caf,.mp4">
  </div>
  <div id="skipped" role="status"></div>
  <ul id="list" aria-label="Files"></ul>
</section>
</main>
<script>
"use strict";
const $ = id => document.getElementById(id);
const kinds = /\.(zip|mp3|m4a|flac|wav|wave|aif|aiff|aifc|aac|adts|ogg|oga|alac|caf|mp4)$/i;
const lost = "The connection to your iPhone was lost. Open Seemless again, then try again.";
let code = "", queue = [], busy = false;

$("form").addEventListener("submit", async e => {
  e.preventDefault();
  code = $("code").value.replace(/\D/g, "");
  $("error").textContent = "";
  if (code.length !== 6) { $("error").textContent = "The code has 6 digits."; return; }
  try {
    const r = await fetch("/hello", { method: "POST", headers: { "X-Seemless-Code": code } });
    if (!r.ok) { $("error").textContent = await r.text(); $("code").select(); return; }
    $("enter").hidden = true; $("send").hidden = false; $("choose").focus();
  } catch { $("error").textContent = lost; }
});

$("choose").addEventListener("click", () => $("files").click());
$("files").addEventListener("change", e => { add([...e.target.files]); e.target.value = ""; });

// a file dropped beside the box must not replace the page
for (const n of ["dragover", "drop"]) window.addEventListener(n, e => e.preventDefault());
window.addEventListener("dragover", () => $("drop").classList.add("over"));
window.addEventListener("dragleave", e => { if (!e.relatedTarget) $("drop").classList.remove("over"); });
window.addEventListener("drop", async e => {
  $("drop").classList.remove("over");
  if ($("send").hidden) return;
  const entries = [...e.dataTransfer.items].map(i => i.webkitGetAsEntry && i.webkitGetAsEntry()).filter(Boolean);
  const plain = [...e.dataTransfer.files];
  if (!entries.length) { add(plain); return; }
  const found = [];
  for (const x of entries) await walk(x, found);
  add(found);
});
async function walk(x, found) {
  if (x.isFile) { found.push(await new Promise((y, n) => x.file(y, n))); return; }
  const reader = x.createReader();
  // a folder is handed over in parts
  for (;;) {
    const part = await new Promise((y, n) => reader.readEntries(y, n));
    if (!part.length) return;
    for (const y of part.sort((a, b) => a.name.localeCompare(b.name, undefined, { numeric: true }))) await walk(y, found);
  }
}

function add(files) {
  const good = files.filter(f => kinds.test(f.name) && !f.name.startsWith("."));
  const left = files.length - good.length;
  $("skipped").textContent = left ? left + (left === 1 ? " file was" : " files were") + " left out: Seemless takes ZIP files and songs." : "";
  for (const f of good) {
    const li = document.createElement("li"), name = document.createElement("div"), state = document.createElement("div"), bar = document.createElement("progress");
    name.className = "name"; name.textContent = f.name; state.className = "state"; bar.max = 1; bar.value = 0;
    bar.setAttribute("aria-label", "Progress of " + f.name);
    li.append(name, state, bar); $("list").append(li);
    const job = { f, li, state, bar };
    put(job, "Waiting"); queue.push(job);
  }
  next();
}
function put(j, text, cls) { j.li.className = cls || ""; j.state.textContent = text; j.bar.hidden = !!cls; }
function fail(j, text) {
  put(j, text, "failed");
  const b = document.createElement("button");
  b.type = "button"; b.className = "plain"; b.textContent = "Try Again";
  b.addEventListener("click", () => { b.remove(); put(j, "Waiting"); j.bar.value = 0; queue.push(j); next(); });
  j.li.append(b);
}
async function next() {
  if (busy) return;
  const j = queue.shift();
  if (!j) return;
  busy = true;
  try { follow(j, await send(j)); } catch (e) { fail(j, e.message || lost); }
  busy = false;
  next();
}
async function send(j) {
  let r;
  try { r = await fetch("/check?name=" + encodeURIComponent(j.f.name) + "&size=" + j.f.size, { headers: { "X-Seemless-Code": code } }); } catch { throw new Error(lost); }
  if (!r.ok) throw new Error(await r.text());
  return new Promise((yes, no) => {
    const x = new XMLHttpRequest();
    x.open("PUT", "/upload?name=" + encodeURIComponent(j.f.name));
    x.setRequestHeader("X-Seemless-Code", code);
    x.upload.onprogress = e => { if (e.total) { j.bar.value = e.loaded / e.total; put(j, "Sending, " + Math.floor(100 * e.loaded / e.total) + "%"); } };
    x.onload = () => { if (x.status === 200) yes(JSON.parse(x.responseText).id); else no(new Error(x.responseText)); };
    x.onerror = x.onabort = () => no(new Error(lost));
    x.send(j.f);
  });
}
// the iPhone adds the songs while the next file is on its way
async function follow(j, id) {
  let misses = 0;
  put(j, "Sent. Waiting to be added");
  j.bar.removeAttribute("value");
  for (;;) {
    await new Promise(r => setTimeout(r, 700));
    let s;
    try {
      const r = await fetch("/status?id=" + encodeURIComponent(id), { headers: { "X-Seemless-Code": code } });
      if (!r.ok) throw 0;
      s = await r.json(); misses = 0;
    } catch { if (++misses < 8) continue; put(j, "Sent. Look at your iPhone to see whether it was added.", "failed"); return; }
    if (s.state === "done") { put(j, s.text, "done"); return; }
    if (s.state === "failed") { put(j, s.text, "failed"); return; }
    if (s.state === "unknown") { put(j, "Sent. Look at your iPhone to see whether it was added.", "failed"); return; }
    if (s.state === "importing") { put(j, s.total ? "Adding song " + Math.min(s.done + 1, s.total) + " of " + s.total : "Adding"); if (s.total) j.bar.value = s.done / s.total; }
  }
}
window.addEventListener("beforeunload", e => { if (busy) e.preventDefault(); });
</script>
</body>
</html>
"""#
}
